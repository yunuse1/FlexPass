import { supabase, invokeFunction } from '../supabase.js';
import { guardPage } from '../auth.js';
import { setButtonBusy, escapeHtml, hideMessage, showMessage, updateRequestBadge, renderTopMenu } from '../ui.js';
import { openTemporaryPasswordDialog } from '../temporary-password.js';

const me = await guardPage({ admin: true });

const pendingList = document.getElementById('pending-list');
const processedList = document.getElementById('processed-list');
const pageMessage = document.getElementById('page-message');
let pendingItems = [];

const dateFormat = new Intl.DateTimeFormat('en-GB', {
  timeZone: 'Europe/Istanbul',
  day: 'numeric',
  month: 'long',
  hour: '2-digit',
  minute: '2-digit',
});
const session_date = (s) => (s ? dateFormat.format(new Date(s)) : '');

const SELECTION = `id, entered_username, status, created_at, processed_at,
  user:profiles!password_reset_requests_user_id_fkey (id, username, full_name, active),
  processor:profiles!password_reset_requests_processed_by_fkey (username)`;

if (me) init();

async function init() {
  renderTopMenu(me);
  document.getElementById('refresh').addEventListener('click', load);

  pendingList.addEventListener('click', async (event) => {
    const button = event.target.closest('button[data-action]');
    if (!button) return;
    const request = pendingItems.find((term) => term.id === button.dataset.id);
    if (!request) return;

    if (button.dataset.action === 'password' && request.user) {
      openTemporaryPasswordDialog(request.user, load);
    }
    if (button.dataset.action === 'reject') {
      if (!confirm(`@${request.entered_username} request be rejected?`)) return;
      const undo = setButtonBusy(button, 'Rejecting…');
      const result = await invokeFunction('admin-members', { action: 'reject_request', request_id: request.id });
      undo();
      if (result.error) return showMessage(pageMessage, result.error);
      await load();
    }
  });

  await load();
  document.getElementById('loading').hidden = true;
  document.getElementById('content').hidden = false;
}

async function load() {
  hideMessage(pageMessage);
  const [b, i] = await Promise.all([
    supabase.from('password_reset_requests').select(SELECTION).eq('status', 'pending').order('created_at', { ascending: true }),
    supabase.from('password_reset_requests').select(SELECTION).neq('status', 'pending').order('processed_at', { ascending: false }).limit(10),
  ]);
  if (b.error || i.error) {
    showMessage(pageMessage, 'Requests could not be loaded. Refresh and try again.');
    return;
  }
  pendingItems = b.data;
  renderPending();
  renderProcessed(i.data);
  updateRequestBadge();
}

function renderPending() {
  if (pendingItems.length === 0) {
    pendingList.innerHTML = '<li class="empty-list">No pending requests.</li>';
    return;
  }
  pendingList.innerHTML = pendingItems.map((term) => {
    const k = term.user;
    const matched = k && k.active;
    return `
      <li class="list-item">
        <div class="list-item__top">
          <div>
            <div class="list-item__name">${matched ? escapeHtml(k.full_name) : `@${escapeHtml(term.entered_username)}`}</div>
            <div class="list-item__sub">${matched ? `@${escapeHtml(k.username)} · ` : ''}${session_date(term.created_at)}</div>
          </div>
          <div class="labels">
            ${matched ? '' : '<span class="label label--error">No matching member</span>'}
          </div>
        </div>
        ${matched ? '' : '<div class="list-item__sub" style="margin-top:8px">No active member has this username. Check with the member and reject if appropriate.</div>'}
        <div class="button-group">
          ${matched ? `<button type="button" class="button button--small" data-action="password" data-id="${term.id}">Set temporary password</button>` : ''}
          <button type="button" class="button button--secondary button--small" data-action="reject" data-id="${term.id}">Reject</button>
        </div>
      </li>`;
  }).join('');
}

function renderProcessed(list) {
  if (list.length === 0) {
    processedList.innerHTML = '<li class="empty-list">No processed requests yet.</li>';
    return;
  }
  processedList.innerHTML = list.map((term) => `
    <li class="list-item">
      <div class="list-item__top">
        <div>
          <div class="list-item__name">@${escapeHtml(term.user?.username ?? term.entered_username)}</div>
          <div class="list-item__sub">${session_date(term.processed_at)}${term.processor ? ` · processed by @${escapeHtml(term.processor.username)}` : ''}</div>
        </div>
        <div class="labels">
          ${term.status === 'completed'
            ? '<span class="label label--success">Password set</span>'
            : '<span class="label label--inactive">Rejected</span>'}
        </div>
      </div>
    </li>`).join('');
}
