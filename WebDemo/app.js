const statusEl = document.querySelector('#status');
const cards = document.querySelector('#cards');
const token = location.hash.slice(1) || sessionStorage.getItem('zhun-token') || '';
sessionStorage.setItem('zhun-token', token);
history.replaceState(null, '', location.pathname);
const headers = { Authorization: 'Bearer ' + token };
let previous;
let outcome = '';
let busy = false;

function element(tag, text, className = '') {
  const node = document.createElement(tag);
  if (text) node.textContent = text;
  if (className) node.className = className;
  return node;
}

async function decide(card, action, reason = '') {
  if (busy) return;
  busy = true;
  try {
    const reqHeaders = { ...headers };
    let body;
    if (action === 'deny' && reason.trim()) {
      reqHeaders['Content-Type'] = 'application/json';
      body = JSON.stringify({ reason: reason.trim() });
    }
    const res = await fetch('/requests/' + card.id + '/' + action, {
      method: 'POST',
      headers: reqHeaders,
      body,
    });
    const labels = { allow: '已允许本次', deny: '已拒绝', pass: '已交回原客户端' };
    outcome = res.ok ? (labels[action] || '已提交') + ' · ' : '请求已失效 · ';
  } catch {
    outcome = '连接中断，请核对原请求状态 · ';
  } finally {
    busy = false;
    previous = undefined;
  }
}

function render(card) {
  const box = element('article', '');
  const remain = Math.max(0, Math.ceil((card.expires_at || 0) - Date.now() / 1000));
  const head = element('div', '', 'card-head');
  head.append(element('span', (card.example ? '示例 · ' : '') + card.source, 'badge'));
  head.append(element('span', remain + 's', 'ttl'));
  box.append(head);
  box.append(element('h2', card.tool_name));
  box.append(element('p', '会话 ' + card.session_id + (card.cwd ? '　目录 ' + card.cwd : ''), 'meta'));
  box.append(element('pre', JSON.stringify(card.tool_input, null, 2)));

  const reasonInput = element('input', '', 'reason');
  reasonInput.type = 'text';
  reasonInput.placeholder = '可选：拒绝时附带原因，便于 Agent 调整方案';
  box.append(reasonInput);

  const actions = element('div', '', 'actions');
  const buttons = [
    ['允许本次', 'allow'],
    [card.source === 'OpenCode' ? '拒绝会话待批项' : '拒绝', 'deny'],
    ['交回原端', 'pass'],
  ];
  for (const [label, action] of buttons) {
    const button = element('button', label, action);
    button.onclick = () => {
      box.querySelectorAll('button').forEach((b) => (b.disabled = true));
      decide(card, action, reasonInput.value);
    };
    actions.append(button);
  }
  box.append(actions);
  return box;
}

async function refresh() {
  try {
    const res = await fetch('/requests', { headers, cache: 'no-store' });
    if (!res.ok) throw Error();
    const rows = await res.json();
    const snapshot = JSON.stringify(rows.map((r) => r.id));
    if (snapshot !== previous) {
      cards.replaceChildren(...rows.map(render));
      previous = snapshot;
    } else {
      const ttlEls = cards.querySelectorAll('.ttl');
      rows.forEach((card, idx) => {
        if (ttlEls[idx]) {
          ttlEls[idx].textContent = Math.max(0, Math.ceil((card.expires_at || 0) - Date.now() / 1000)) + 's';
        }
      });
    }
    statusEl.textContent = outcome + (rows.length ? '待处理 ' + rows.length + ' 条' : '暂无待审批请求');
  } catch {
    cards.replaceChildren();
    previous = undefined;
    statusEl.textContent = '连接不可用，请用启动时提供的完整地址重新打开。';
  } finally {
    setTimeout(refresh, 450);
  }
}

refresh();
