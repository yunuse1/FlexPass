import { supabase } from './supabase.js';
import { formatDateTime } from './class-helpers.js';

const REFRESH_MS = 60 * 1000;
let dialog;
let timer;
let channel;
let lastCount = null;
const listeners = [];
let pendingRefresh;
let hiddenAt = 0;

function escapeHtml(body) {
  return String(body ?? '').replace(/[&<>"']/g, (c) => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
  }[c]));
}

export function notificationButtonHtml() {
  return `
    <button type="button" class="top-menu__button notification-button" id="notification-button" aria-label="Notifications">
      <svg viewBox="0 0 24 24" width="22" height="22" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">
        <path d="M18 8a6 6 0 0 0-12 0c0 7-3 9-3 9h18s-3-2-3-9"/><path d="M13.7 21a2 2 0 0 1-3.4 0"/>
      </svg>
      <span class="notification-count" id="notification-count" hidden></span>
    </button>`;
}

//   Refresh is deferred until the dialog closes.
export function onLiveRefresh(fn) {
  listeners.push(fn);
}

function refreshPages() {
  clearTimeout(pendingRefresh);
  pendingRefresh = setTimeout(() => {
    if (document.querySelector('dialog[open]')) {
      const dialogs = document.querySelectorAll('dialog[open]');
      dialogs.forEach((d) => d.addEventListener('close', refreshPages, { once: true }));
      return;
    }
    listeners.forEach((fn) => { try { fn(); } catch {  } });
  }, 600);
}

export function startNotifications(userId) {
  const button = document.getElementById('notification-button');
  if (!button) return;
  button.addEventListener('click', openList);
  updateUnreadCount();
  clearInterval(timer);
  timer = setInterval(() => {
    if (document.visibilityState === 'visible') updateUnreadCount();
  }, REFRESH_MS);
  document.addEventListener('visibilitychange', () => {
    if (document.visibilityState === 'hidden') {
      hiddenAt = Date.now();
      return;
    }
    updateUnreadCount();
    if (hiddenAt && Date.now() - hiddenAt > 20 * 1000) refreshPages();
  });
  if (userId && !channel) connectRealtime(userId);
}

function connectRealtime(userId) {
  channel = supabase
    .channel(`notifications-${userId}`)
    .on('postgres_changes',
      { event: 'INSERT', schema: 'public', table: 'notifications', filter: `recipient_id=eq.${userId}` },
      () => {
        updateUnreadCount();
        if (dialog?.open) renderList();
        refreshPages();
      })
    .subscribe();
}

export async function updateUnreadCount() {
  const badge = document.getElementById('notification-count');
  const button = document.getElementById('notification-button');
  if (!badge) return;
  const { count } = await supabase
    .from('notifications')
    .select('id', { count: 'exact', head: true })
    .eq('is_read', false);
  const n = count ?? 0;
  if (lastCount !== null && n > lastCount) refreshPages();
  lastCount = n;
  badge.textContent = n > 99 ? '99+' : String(n);
  badge.hidden = n === 0;
  button.setAttribute('aria-label', n ? `Notifications, ${n} unread` : 'Notifications');
}

export async function markAsRead(ids = null) {
  let query = supabase.from('notifications').update({ is_read: true }).eq('is_read', false);
  if (ids) query = query.in('id', ids);
  await query;
  await updateUnreadCount();
}

function createDialog() {
  dialog = document.createElement('dialog');
  dialog.className = 'dialog';
  dialog.setAttribute('aria-labelledby', 'nl-title');
  dialog.innerHTML = `
    <div class="dialog__title">
      <h2 id="nl-title">Notifications</h2>
      <button type="button" class="dialog__close" data-close aria-label="Close">×</button>
    </div>
    <div class="dialog__body">
      <button type="button" class="button button--secondary button--small" id="nl-all" hidden>Mark all as read</button>
      <ul class="notification-list" id="nl-list"></ul>
    </div>`;
  document.body.appendChild(dialog);
  dialog.querySelector('[data-close]').addEventListener('click', () => dialog.close());
  dialog.querySelector('#nl-all').addEventListener('click', async () => {
    await markAsRead();
    await renderList();
  });
  dialog.querySelector('#nl-list').addEventListener('click', async (event) => {
    const item = event.target.closest('a[data-id]');
    if (!item) return;
    event.preventDefault();
    if (item.dataset.read !== '1') await markAsRead([item.dataset.id]);
    const target = item.getAttribute('href');
    if (target && target !== '#' && target !== window.location.pathname) window.location.href = target;
    else {
      dialog.close();
      window.location.reload();
    }
  });
}

async function renderList() {
  const list = dialog.querySelector('#nl-list');
  const { data, error } = await supabase
    .from('notifications')
    .select('id, type, title, body, link, is_read, created_at')
    .order('created_at', { ascending: false })
    .limit(50);
  if (error) {
    list.innerHTML = '<li class="empty-list">Notifications could not be loaded.</li>';
    return;
  }
  dialog.querySelector('#nl-all').hidden = !data.some((entry) => !entry.is_read);
  list.innerHTML = data.length === 0
    ? '<li class="empty-list">No notifications yet.</li>'
    : data.map((entry) => `
      <li>
        <a href="${escapeHtml(entry.link || '#')}" data-id="${entry.id}" data-read="${entry.is_read ? '1' : '0'}"
           class="notification ${entry.is_read ? '' : 'notification--new'} ${['rejected', 'booking_cancelled', 'removed', 'cancelled', 'penalty', 'cancellation_rejected', 'cancellation_request', 'penalty_appeal', 'penalty_appeal_rejected'].includes(entry.type) ? 'notification--warning' : ''}">
          <span class="notification__title">${escapeHtml(entry.title)}</span>
          <span class="notification__text">${escapeHtml(entry.body)}</span>
          <span class="notification__time">${escapeHtml(formatDateTime(entry.created_at))}</span>
        </a>
      </li>`).join('');
}

async function openList() {
  if (!dialog) createDialog();
  dialog.querySelector('#nl-list').innerHTML = '<li class="empty-list"><span class="spinner" aria-hidden="true"></span> Loading…</li>';
  dialog.showModal();
  await renderList();
}
