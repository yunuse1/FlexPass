import { logout, PAGES } from './auth.js';
import { supabase } from './supabase.js';
import { notificationButtonHtml, startNotifications, onLiveRefresh } from './notifications.js';
import { avatarHtml, loadPhotos } from './avatar.js';

import { BRAND, getFacility, getTerms, loadFacility, MARK_SVG } from './brand.js';

export function showMessage(box, body, type = 'error') {
  if (!box) return;
  box.className = `message message--${type}`;
  box.textContent = body;
  box.hidden = false;
  box.setAttribute('role', type === 'error' ? 'alert' : 'status');
}

export function hideMessage(box) {
  if (box) box.hidden = true;
}

export function setButtonBusy(button, body = 'Please wait…') {
  const old = button.innerHTML;
  button.disabled = true;
  button.innerHTML = `<span class="spinner" aria-hidden="true"></span> ${body}`;
  return () => {
    button.disabled = false;
    button.innerHTML = old;
  };
}

export function initPasswordToggles(root = document) {
  root.querySelectorAll('.password-box').forEach((box) => {
    const input = box.querySelector('input');
    const button = box.querySelector('button');
    button.addEventListener('click', () => {
      const hidden = input.type === 'password';
      input.type = hidden ? 'text' : 'password';
      button.textContent = hidden ? 'Hide' : 'Show';
      button.setAttribute('aria-pressed', String(hidden));
    });
  });
}

export function escapeHtml(body) {
  return String(body ?? '').replace(/[&<>"']/g, (c) => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
  }[c]));
}

export async function renderTopMenu(profile, options = {}) {
  const menuHost = document.getElementById('top-menu');
  if (!menuHost) return;
  const current = window.location.pathname;
  await loadFacility();
  const links = options.logoutOnly ? [] : menuLinks(profile.role);

  menuHost.className = 'top-menu';
  menuHost.innerHTML = `
    <div class="top-menu__inner">
      <a class="top-menu__title" href="${PAGES.home}"><span class="mascot" aria-hidden="true">${BRAND.logo}</span><span class="facility-name">${escapeHtml(getFacility().name)}</span></a>
      ${options.logoutOnly ? '' : notificationButtonHtml()}
      ${options.logoutOnly ? '' : `<a class="profile-button" href="${PAGES.profile}" aria-label="My profile" ${current === PAGES.profile ? 'aria-current="page"' : ''}>${avatarHtml(profile.id, profile.full_name, 36)}</a>`}
      <button type="button" class="top-menu__button" id="logout-button">Sign out</button>
    </div>
    <nav class="top-menu__links" aria-label="Main menu" ${links.length ? '' : 'hidden'}>
      ${links.map((b) => `
        <a href="${b.address}" ${current === b.address ? 'aria-current="page"' : ''}>
          ${escapeHtml(b.name)}${b.badge ? `<span class="badge" id="${b.badge}" hidden></span>` : ''}
        </a>`).join('')}
    </nav>`;
  const logoutButton = document.getElementById('logout-button');
  logoutButton.addEventListener('click', () => {
    setButtonBusy(logoutButton, 'Signing out…');
    logout();
  });
  if (options.logoutOnly) return;
  startNotifications(profile.id);
  loadPhotos();
  if (profile.role === 'admin') updateRequestBadge();
  if (profile.role !== 'member') updateApprovalBadge();
  onLiveRefresh(() => {
    if (profile.role === 'admin') updateRequestBadge();
    if (profile.role !== 'member') updateApprovalBadge();
  });
  menuHost.querySelector('[aria-current="page"]')?.scrollIntoView({ block: 'nearest', inline: 'center' });
}

function menuLinks(role) {
  const S = PAGES;
  const terms = getTerms(getFacility().type);
  const home = { address: S.home, name: '🏠 Home' };
  if (role === 'member') {
    return [
      home,
      { address: S.classes, name: `◆ ${terms.sessions}` },
      { address: S.myBookingStatus, name: '✅ My bookings' },
      { address: S.myMembership, name: '💳 My Membership' },
      { address: S.myAttendance, name: '📋 My check-ins' },
      { address: S.myPenaltyPoints, name: '🟥 My penalty points' },
    ];
  }
  const approvals = { address: S.approvals, name: '📥 Approvals', badge: 'approval-badge' };
  const classManagement = { address: S.classManagement, name: `🗓️ ${terms.session} management` };
  const penalties = { address: S.penalties, name: '🟥 Penalty points' };
  const members = { address: S.adminMembers, name: '👥 Members' };
  const settings = { address: S.settings, name: '⚙️ Settings' };
  if (role === 'instructor') {
    return [home, { address: S.myClasses, name: `◆ My ${terms.sessions.toLowerCase()}` }, approvals, classManagement, penalties, members, settings];
  }
  // Administrators do not have a "My classes" menu item.
  return [
    home,
    { address: S.dashboard, name: '📊 Dashboard' },
    approvals,
    classManagement,
    { address: S.attendance, name: '📋 Check-in' },
    penalties,
    members,
    { address: S.plans, name: '💳 Plans' },
    { address: S.adminRequests, name: '🔐 Password requests', badge: 'request-badge' },
    settings,
  ];
}

export async function updateApprovalBadge() {
  const badge = document.getElementById('approval-badge');
  if (!badge) return;
  const [bookingCount, term, i] = await Promise.all([
    supabase.from('bookings').select('id', { count: 'exact', head: true }).eq('status', 'pending'),
    supabase.from('cancellation_requests').select('id', { count: 'exact', head: true }).eq('status', 'pending'),
    supabase.from('penalty_appeals').select('id', { count: 'exact', head: true }).eq('status', 'pending'),
  ]);
  const count = (bookingCount.count ?? 0) + (term.count ?? 0) + (i.count ?? 0);
  badge.textContent = String(count);
  badge.hidden = !count;
}

export async function updateRequestBadge() {
  const badge = document.getElementById('request-badge');
  if (!badge) return;
  const { count } = await supabase
    .from('password_reset_requests')
    .select('id', { count: 'exact', head: true })
    .eq('status', 'pending');
  badge.textContent = String(count ?? 0);
  badge.hidden = !count;
}

export function showPageNotice(body, type = 'success') {
  const box = document.getElementById('page-message');
  if (!box) return;
  showMessage(box, body, type);
  box.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
}

export function whatsappNotice(groupLink, instructorLink = null, body = null) {
  const box = document.getElementById('page-message');
  if (!box) return;
  box.className = 'message message--warning';
  box.setAttribute('role', 'alert');
  box.hidden = false;
  const buttons = [
    instructorLink ? `<a class="button button--small button--whatsapp" href="${escapeHtml(instructorLink)}" target="_blank" rel="noopener">Message instructor on WhatsApp</a>` : '',
    groupLink ? `<a class="button button--small ${instructorLink ? 'button--secondary' : 'button--whatsapp'}" href="${escapeHtml(groupLink)}" target="_blank" rel="noopener">Open WhatsApp group</a>` : '',
  ].join('');
  box.innerHTML = `
    ${body ?? '<strong>Your cancellation was recorded.</strong> Your instructor was notified in the app. Please also let them know on WhatsApp.'}
    ${buttons ? `<div class="button-group" style="margin-top:10px">${buttons}</div>` : ''}`;
  box.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
}

export { MARK_SVG };
