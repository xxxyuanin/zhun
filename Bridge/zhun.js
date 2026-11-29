// Zhun OpenCode 1.x plugin. The native client can always answer first.
import { connect } from "node:net"
import { homedir } from "node:os"
import { join } from "node:path"

const MAX_FIELD_CHARS = 6000
const MAX_PAYLOAD_BYTES = 240 * 1024

function truncateValue(value, limit = MAX_FIELD_CHARS) {
  if (typeof value === "string") {
    if (value.length > limit) {
      return {
        value: `${value.slice(0, limit)}\n… [已截断 ${value.length - limit} 字符]`,
        truncated: true,
      }
    }
    return { value, truncated: false }
  }
  if (Array.isArray(value)) {
    let truncated = false
    const out = []
    for (const item of value.slice(0, 40)) {
      const res = truncateValue(item, limit)
      out.push(res.value)
      truncated ||= res.truncated
    }
    if (value.length > 40) {
      out.push(`… [已截断其余 ${value.length - 40} 项]`)
      truncated = true
    }
    return { value: out, truncated }
  }
  if (value && typeof value === "object") {
    let truncated = false
    const out = {}
    const entries = Object.entries(value)
    for (const [k, v] of entries.slice(0, 50)) {
      const res = truncateValue(v, limit)
      out[k] = res.value
      truncated ||= res.truncated
    }
    if (entries.length > 50) {
      out._truncated_keys = `已截断其余 ${entries.length - 50} 个字段`
      truncated = true
    }
    return { value: out, truncated }
  }
  return { value, truncated: false }
}

function serializeRecord(base) {
  let { value: toolInput, truncated } = truncateValue(base.tool_input)
  let record = { ...base, tool_input: toolInput, truncated }
  let line = JSON.stringify(record) + "\n"
  if (Buffer.byteLength(line, "utf8") > MAX_PAYLOAD_BYTES) {
    const shrunk = truncateValue(base.tool_input, 800)
    record = { ...base, tool_input: shrunk.value, truncated: true }
    line = JSON.stringify(record) + "\n"
  }
  if (Buffer.byteLength(line, "utf8") > MAX_PAYLOAD_BYTES) {
    record = { ...base, tool_input: { patterns: base.tool_input?.patterns ?? [], _notice: "元数据过大，已省略显示" }, truncated: true }
    line = JSON.stringify(record) + "\n"
  }
  return line
}

function parseDecision(raw) {
  try {
    const parsed = JSON.parse(raw)
    if (typeof parsed === "string") return parsed
    if (parsed && typeof parsed === "object" && typeof parsed.action === "string") {
      return parsed.action
    }
  } catch {}
  return null
}

export const ZhunPlugin = async ({ client, directory }) => {
  const active = new Map()
  const socketPath = join(homedir(), "Library/Application Support/Zhun/zhun.sock")

  return {
    event: async ({ event }) => {
      const data = event.properties
      if (event.type === "permission.replied") {
        const key = data?.requestID ?? data?.permissionID
        active.get(key)?.destroy()
        active.delete(key)
        return
      }
      if (event.type !== "permission.asked" || !data?.id || !data.sessionID || active.has(data.id)) return

      const line = serializeRecord({
        agent: "opencode",
        hook_event_name: "PermissionRequest",
        session_id: data.sessionID,
        cwd: directory,
        tool_name: data.permission || "permission",
        tool_input: {
          patterns: data.patterns,
          metadata: data.metadata,
          tool: data.tool,
        },
      })

      const socket = connect(socketPath)
      active.set(data.id, socket)
      socket.setEncoding("utf8")
      socket.setTimeout(94000, () => socket.destroy())
      socket.on("error", () => socket.destroy())
      socket.on("close", () => {
        if (active.get(data.id) === socket) active.delete(data.id)
      })
      socket.once("connect", () => socket.write(line))

      let response = ""
      socket.on("data", (chunk) => {
        response += chunk
        if (response.length > 2048) return socket.destroy()
        if (!response.endsWith("\n")) return
        if (active.get(data.id) !== socket) return
        const action = parseDecision(response.trim())
        socket.destroy()
        if (action !== "allow" && action !== "allow_always" && action !== "deny") return
        const replyMode = action === "allow_always" ? "always" : (action === "allow" ? "once" : "reject")
        void client.postSessionIdPermissionsPermissionId({
          path: { id: data.sessionID, permissionID: data.id },
          query: { directory },
          body: { response: replyMode },
        }).catch(() => {}) // A native client may already have resolved this ID.
      })
    },
  }
}
