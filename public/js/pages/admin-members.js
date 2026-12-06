import { supabase, invokeFunction } from '../supabase.js';
import { guardPage } from '../auth.js';
import { setButtonBusy, escapeHtml, hideMessage, showMessage, renderTopMenu } from '../ui.js';
import { openTemporaryPasswordDialog, randomPassword } from '../temporary-password.js';
import { avatarHtml } from '../avatar.js';
import { today, rpc } from '../class-helpers.js';
import { statusBadge, formatMoney, planLabel, formatDateYear, PLAN_KIND_LABELS, PAYMENT_METHOD_LABELS, formatTimestamp } from '../membership-helpers.js';

const USERNAME_PATTERN = /^[a-z0-9._]{3,30}$/;

// Membership dialog state (declared before init runs; avoids a temporal-dead-zone error)
const membershipDialog = document.getElementById('membership-dialog');
const membershipMessage = document.getElementById('membership-message');
const paymentForm = document.getElementById('payment-form');
const freezeForm = document.getElementById('freeze-form');
const assignmentForm = document.getElementById('assign-form');
let membershipMember = null;
let currentMembership = null;
let plans = [];

const me = await guardPage({ roles: ['instructor', 'admin'] });
const isAdmin = me?.role === 'admin';

let members = [];
let roleFilter = 'all';
const notes = new Map();
let editing = null;

const list = document.getElementById('member-list');
const search = document.getElementById('search');
const showInactive = document.getElementById('show-inactive');
const counter = document.getElementById('counter');
const pageMessage = document.getElementById('page-message');

const dialog = document.getElementById('member-dialog');
const form = document.getElementById('member-form');
const formMessage = document.getElementById('member-message');
const createdDialog = document.getElementById('created-dialog');

if (me) init();

async function init() {
  renderTopMenu(me);
  document.getElementById('new-member-button').hidden = !isAdmin;
  document.getElementById('note-field').hidden = !isAdmin;

  document.querySelectorAll('dialog [data-close]').forEach((d) =>
    d.addEventListener('click', () => d.closest('dialog').close()));
  document.getElementById('new-member-button').addEventListener('click', () => openDialog(null));
  document.getElementById('password-generate').addEventListener('click', () => {
    form.temporary_password.value = randomPassword();
  });
  document.getElementById('dialog-temporary-password').addEventListener('click', () => {
    if (!editing) return;
    const member = editing;
    dialog.close();
    openTemporaryPasswordDialog(member, loadData);
  });
  document.getElementById('unlock').addEventListener('click', unlock);
  document.getElementById('member-delete').addEventListener('click', deleteMember);
  document.getElementById('role-filter').addEventListener('click', (event) => {
    const b = event.target.closest('button[data-role]');
    if (!b) return;
    roleFilter = b.dataset.role;
    document.querySelectorAll('#role-filter button').forEach((x) => x.setAttribute('aria-selected', String(x === b)));
    renderList();
  });
  form.addEventListener('submit', save);
  initMembership();
  search.addEventListener('input', renderList);
  showInactive.addEventListener('change', renderList);

  form.username.addEventListener('input', () => {
    const clean = form.username.value.toLowerCase().replace(/\s/g, '');
    if (clean !== form.username.value) form.username.value = clean;
  });

  list.addEventListener('click', (event) => {
    const button = event.target.closest('button[data-action]');
    if (!button) return;
    const member = members.find((u) => u.id === button.dataset.id);
    if (!member) return;
    if (button.dataset.action === 'edit') openDialog(member);
    if (button.dataset.action === 'password') openTemporaryPasswordDialog(member, loadData);
    if (button.dataset.action === 'membership') openMembership(member);
  });

  await loadData();
  document.getElementById('loading').hidden = true;
  document.getElementById('content').hidden = false;
}

async function loadData() {
  const [p, n] = await Promise.all([
    supabase
      .from('profiles')
      .select('id, username, full_name, phone, emergency_contact_name, emergency_contact_phone, role, active, must_change_password, created_at')
      .order('created_at', { ascending: false }),
    isAdmin ? supabase.from('admin_notes').select('user_id, note') : Promise.resolve({ data: [] }),
  ]);
  if (p.error) {
    showMessage(pageMessage, 'Members could not be loaded. Refresh and try again.');
    return;
  }
  members = p.data;
  notes.clear();
  (n.data ?? []).forEach((s) => notes.set(s.user_id, s.note));
  renderList();
}

function lowerCase(s) {
  return String(s ?? '').toLocaleLowerCase('en-GB');
}

function renderList() {
  const searched = lowerCase(search.value.trim());
  const visible = members.filter((u) =>
    (showInactive.checked || u.active) &&
    (roleFilter === 'all' || u.role === roleFilter) &&
    (!searched || lowerCase(u.full_name).includes(searched) || u.username.includes(searched)));

  const activeCount = members.filter((u) => u.active).length;
  counter.textContent = `${activeCount} active members` +
    (members.length > activeCount ? `, ${members.length - activeCount} inactive` : '') +
    (searched ? ` · ${visible.length} results` : '');

  if (visible.length === 0) {
    list.innerHTML = `<li class="empty-list">${searched ? 'No matching members.' : 'No members yet. Use + New member to add one.'}</li>`;
    return;
  }

  list.innerHTML = visible.map((u) => {
    const labels = [];
    if (u.role === 'admin') labels.push('<span class="label label--admin">Administrator</span>');
    if (u.role === 'instructor') labels.push('<span class="label label--instructor">Instructor</span>');
    if (u.role === 'member') labels.push('<span class="label">Member</span>');
    if (!u.active) labels.push('<span class="label label--inactive">Inactive</span>');
    if (u.active && u.must_change_password) labels.push('<span class="label label--warning">Password pending</span>');
    const phone = u.phone
      ? `<div class="list-item__sub">Phone: <a href="tel:${escapeHtml(u.phone.replace(/[^\d+]/g, ''))}">${escapeHtml(u.phone)}</a></div>`
      : '';
    const emergency = u.emergency_contact_name || u.emergency_contact_phone
      ? `<div class="list-item__sub">Emergency: ${escapeHtml(u.emergency_contact_name ?? '')}${u.emergency_contact_phone ? ` · <a href="tel:${escapeHtml(u.emergency_contact_phone.replace(/[^\d+]/g, ''))}">${escapeHtml(u.emergency_contact_phone)}</a>` : ''}</div>`
      : '';
    const noteText = isAdmin && notes.get(u.id)
      ? `<div class="list-item__sub">Note: ${escapeHtml(notes.get(u.id))}</div>`
      : '';
    return `
      <li class="list-item ${u.active ? '' : 'list-item--inactive'}">
        <div class="list-item__top">
          <div class="person" style="align-items:flex-start">
            ${avatarHtml(u.id, u.full_name, 40)}
            <div>
              <div class="list-item__name">${escapeHtml(u.full_name)}</div>
              <div class="list-item__sub">@${escapeHtml(u.username)}${u.id === me.id ? ' (you)' : ''}</div>
            </div>
          </div>
          <div class="labels">${labels.join('')}</div>
        </div>
        ${phone}${emergency}${noteText}
        <div class="button-group" ${isAdmin ? '' : 'hidden'}>
          <button type="button" class="button button--small" data-action="edit" data-id="${u.id}">Edit</button>
          <button type="button" class="button button--secondary button--small" data-action="password" data-id="${u.id}">Temporary password</button>
          ${u.role === 'member' && u.active ? `<button type="button" class="button button--secondary button--small" data-action="membership" data-id="${u.id}">Membership</button>` : ''}
        </div>
      </li>`;
  }).join('');
}

function openDialog(member) {
  editing = member;
  hideMessage(formMessage);
  form.reset();

  const newValue = !member;
  document.getElementById('member-dialog-title').textContent = newValue ? 'New member' : 'Edit member';
  document.getElementById('temporary-password-field').hidden = !newValue;
  document.getElementById('active-field').hidden = newValue;
  document.getElementById('edit-extras').hidden = newValue;
  document.getElementById('member-delete').hidden = newValue || member.id === me.id;
  form.temporary_password.required = newValue;

  if (newValue) {
    form.temporary_password.value = randomPassword();
    form.active.checked = true;
    form.role.value = 'member';
  } else {
    form.username.value = member.username;
    form.full_name.value = member.full_name;
    form.phone.value = member.phone ?? '';
    form.emergency_contact_name.value = member.emergency_contact_name ?? '';
    form.emergency_contact_phone.value = member.emergency_contact_phone ?? '';
    form.role.value = member.role;
    form.active.checked = member.active;
    form.note.value = notes.get(member.id) ?? '';
  }
  dialog.showModal();
  if (newValue) form.username.focus();
}

async function save(event) {
  event.preventDefault();
  hideMessage(formMessage);

  const data = {
    username: form.username.value.trim().toLowerCase(),
    full_name: form.full_name.value.trim(),
    phone: form.phone.value.trim(),
    emergency_contact_name: form.emergency_contact_name.value.trim(),
    emergency_contact_phone: form.emergency_contact_phone.value.trim(),
    role: form.role.value,
  };
  if (isAdmin) data.note = form.note.value.trim();

  if (!USERNAME_PATTERN.test(data.username)) {
    return showMessage(formMessage, 'Username must have 3–30 lowercase letters, digits, dots or underscores.');
  }
  if (!data.full_name) return showMessage(formMessage, 'Full name is required.');

  let body;
  if (!editing) {
    const password = form.temporary_password.value.trim();
    if (password.length < 8) return showMessage(formMessage, 'Temporary password must be at least eight characters.');
    body = { action: 'create', ...data, temporary_password: password };
  } else {
    const active = form.active.checked;
    if (editing.id === me.id && (!active || data.role !== 'admin')) {
      const confirmed = confirm('You are removing your own administrator access or deactivating your account. Continue?');
      if (!confirmed) return;
    } else if (editing.active && !active) {
      const confirmed = confirm(`${editing.full_name} will be deactivated and unable to sign in. Open bookings will be cancelled. Continue?`);
      if (!confirmed) return;
    } else if (editing.role === 'member' && data.role !== 'member') {
      const confirmed = confirm(`${editing.full_name} will no longer be a member; open bookings will be cancelled. Continue?`);
      if (!confirmed) return;
    }
    body = { action: 'update', id: editing.id, ...data, active };
  }

  const undo = setButtonBusy(document.getElementById('save-button'), 'Saving…');
  const result = await invokeFunction('admin-members', body);
  undo();
  if (result.error) return showMessage(formMessage, result.error);

  dialog.close();
  if (!editing) {
    document.getElementById('generated-username').textContent = data.username;
    document.getElementById('generated-password').textContent = body.temporary_password;
    createdDialog.showModal();
  } else if (editing.id === me.id && (!body.active || body.role !== 'admin')) {
    window.location.replace('/home.html');
    return;
  } else {
    showMessage(pageMessage, result.message ?? 'Saved.', 'success');
  }
  await loadData();
}

async function unlock() {
  if (!editing) return;
  const button = document.getElementById('unlock');
  const undo = setButtonBusy(button, 'Unlocking…');
  const result = await invokeFunction('admin-members', { action: 'unlock', username: editing.username });
  undo();
  if (result.error) return showMessage(formMessage, result.error);
  showMessage(formMessage, 'Sign-in unlocked. The member can try again now.', 'success');
}

async function deleteMember() {
  if (!editing || !isAdmin) return;
  const u = editing;
  if (u.id === me.id) return showMessage(formMessage, 'You cannot delete your own account.');
  const written = prompt(
    `${u.full_name} will be permanently deleted, including bookings, check-ins, penalties, notifications and photo. This cannot be undone.\n\n` +
    `Type the username to confirm: ${u.username}\n(To prevent sign-in only, deactivate the account instead.)`,
  );
  if (written === null) return;
  if (written.trim().toLowerCase() !== u.username) {
    return showMessage(formMessage, 'Username did not match; account was not deleted.');
  }
  const undo = setButtonBusy(document.getElementById('member-delete'), 'Deleting…');
  const result = await invokeFunction('admin-members', { action: 'delete', id: u.id });
  undo();
  if (result.error) return showMessage(formMessage, result.error);
  dialog.close();
  showMessage(pageMessage, `${u.full_name} was permanently deleted.`, 'success');
  await loadData();
}

// ---------- Membership ----------

function initMembership() {
  membershipDialog.querySelector('[data-close]').addEventListener('click', () => membershipDialog.close());
  assignmentForm.plan.addEventListener('change', applyPlanPrice);
  assignmentForm.addEventListener('submit', assignPlan);
  paymentForm.addEventListener('submit', savePayment);
  freezeForm.addEventListener('submit', freeze);
  document.getElementById('unfreeze-button').addEventListener('click', unfreeze);
  document.getElementById('membership-cancel').addEventListener('click', cancelMembership);
}

function applyPlanPrice() {
  const plan = plans.find((p) => p.id === assignmentForm.plan.value);
  assignmentForm.amount.value = plan ? String(plan.price) : '';
}

async function openMembership(member) {
  membershipMember = member;
  hideMessage(membershipMessage);
  document.getElementById('membership-member').textContent = `${member.full_name} · @${member.username}`;
  document.getElementById('membership-current').innerHTML = '<p class="muted">Loading…</p>';
  document.getElementById('membership-actions').hidden = true;
  paymentForm.reset();
  freezeForm.reset();
  assignmentForm.reset();
  assignmentForm.start.value = today();
  membershipDialog.showModal();

  const { data: planRows, error } = await supabase
    .from('membership_plans')
    .select('id, name, kind, credits, price, max_freeze_days')
    .eq('active', true)
    .order('sort')
    .order('name');
  if (error) showMessage(membershipMessage, 'Plans could not be loaded.');
  plans = planRows ?? [];
  assignmentForm.plan.innerHTML = plans.length
    ? plans.map((p) => `<option value="${p.id}">${escapeHtml(planLabel(p))} · ${escapeHtml(formatMoney(p.price))}</option>`).join('')
    : '<option value="">No active plans</option>';
  applyPlanPrice();
  await loadMembership();
}

async function loadMembership() {
  const { data, error } = await supabase
    .from('memberships')
    .select('id, status, start_date, end_date, credits_left, frozen_from, frozen_until, plan_id, membership_plans(name, kind, credits, max_freeze_days)')
    .eq('member_id', membershipMember.id)
    .order('created_at', { ascending: false })
    .limit(1);
  const container = document.getElementById('membership-current');
  if (error) {
    container.innerHTML = '<p class="muted">Membership could not be loaded.</p>';
    return;
  }
  currentMembership = data?.[0] ?? null;
  const m = currentMembership;
  const valid = m && (m.status === 'active' || m.status === 'frozen');
  document.getElementById('membership-actions').hidden = !valid;
  document.getElementById('assign-warning').hidden = !valid;
  if (!m) {
    container.innerHTML = '<p class="muted">No membership yet. Assign a plan below.</p>';
    return;
  }
  const plan = m.membership_plans;
  const credit = m.credits_left == null ? 'Unlimited' : `${m.credits_left} left`;
  const { data: payments } = await supabase
    .from('payments')
    .select('amount, method, paid_at, note')
    .eq('membership_id', m.id)
    .order('paid_at', { ascending: false })
    .limit(5);
  container.innerHTML = `
    <div class="membership-top">
      <div>
        <div class="list-item__name">${escapeHtml(plan?.name ?? 'Plan')}</div>
        <div class="list-item__sub">${escapeHtml(PLAN_KIND_LABELS[plan?.kind] ?? '')} · ${escapeHtml(credit)}</div>
      </div>
      ${statusBadge(m.status)}
    </div>
    <div class="list-item__sub">${escapeHtml(formatDateYear(m.start_date))} – ${escapeHtml(formatDateYear(m.end_date))}</div>
    ${m.frozen_from ? `<div class="list-item__sub">Freeze: ${escapeHtml(formatDateYear(m.frozen_from))} – ${escapeHtml(formatDateYear(m.frozen_until))}</div>` : ''}
    ${payments?.length ? `<div class="table-wrap" style="margin-top:10px"><table class="table"><tbody>${payments.map((o) => `
      <tr><td>${escapeHtml(formatTimestamp(o.paid_at))}</td><td>${escapeHtml(PAYMENT_METHOD_LABELS[o.method] ?? o.method)}</td>
      <td class="count">${escapeHtml(formatMoney(o.amount))}</td></tr>`).join('')}</tbody></table></div>` : '<p class="muted">No payments recorded.</p>'}`;

  const limit = plan?.max_freeze_days ?? 0;
  const scheduled = Boolean(m.frozen_from);
  freezeForm.hidden = scheduled || m.status !== 'active' || limit === 0;
  document.getElementById('unfreeze-button').hidden = !scheduled;
  document.getElementById('freeze-info').textContent = scheduled
    ? 'A freeze is scheduled or in effect. Unfreeze to end it early.'
    : limit === 0 ? 'This plan does not allow freezing.' : `Up to ${limit} day${limit === 1 ? '' : 's'}; the end date is extended by the frozen days.`;
  freezeForm.from.min = today();
  freezeForm.until.min = today();
}

async function handleMembershipAction(button, busyText, call, success) {
  hideMessage(membershipMessage);
  const undo = setButtonBusy(button, busyText);
  const result = await call();
  undo();
  if (result.error) {
    showMessage(membershipMessage, result.error);
    return false;
  }
  showMessage(membershipMessage, success, 'success');
  await loadMembership();
  return true;
}

async function assignPlan(event) {
  event.preventDefault();
  const planId = assignmentForm.plan.value;
  if (!planId) return showMessage(membershipMessage, 'Choose a plan.');
  if (!assignmentForm.start.value) return showMessage(membershipMessage, 'Start date is required.');
  const amount = assignmentForm.amount.value === '' ? 0 : Number(assignmentForm.amount.value);
  if (!(amount >= 0)) return showMessage(membershipMessage, 'Payment amount must be 0 or more.');
  const valid = currentMembership && ['active', 'frozen'].includes(currentMembership.status);
  if (valid && !confirm(`${membershipMember.full_name}'s current membership will be cancelled and replaced. Continue?`)) return;
  const ok = await handleMembershipAction(document.getElementById('assign-button'), 'Assigning…', () => rpc('membership_assign', {
    p_member_id: membershipMember.id,
    p_plan_id: planId,
    p_start_date: assignmentForm.start.value,
    p_payment_amount: amount > 0 ? amount : null,
    p_payment_method: amount > 0 ? assignmentForm.elements.method.value : null,
  }), 'Plan assigned.');
  if (ok) paymentForm.reset();
}

async function savePayment(event) {
  event.preventDefault();
  if (!currentMembership) return;
  const amount = Number(paymentForm.amount.value);
  if (!(amount > 0)) return showMessage(membershipMessage, 'Payment amount must be greater than 0.');
  const ok = await handleMembershipAction(document.getElementById('payment-save'), 'Saving…', () => rpc('payment_record', {
    p_membership_id: currentMembership.id,
    p_amount: amount,
    p_method: paymentForm.elements.method.value,
    p_note: paymentForm.note.value.trim() || null,
  }), 'Payment recorded.');
  if (ok) paymentForm.reset();
}

async function freeze(event) {
  event.preventDefault();
  if (!currentMembership) return;
  const start = freezeForm.from.value;
  const end = freezeForm.until.value;
  if (!start || !end) return showMessage(membershipMessage, 'Choose both freeze dates.');
  if (end < start) return showMessage(membershipMessage, 'The end of the freeze cannot be before its start.');
  const ok = await handleMembershipAction(document.getElementById('freeze-button'), 'Freezing…', () => rpc('membership_freeze', {
    p_membership_id: currentMembership.id,
    p_from_date: start,
    p_until_date: end,
  }), 'Freeze saved.');
  if (ok) freezeForm.reset();
}

async function unfreeze() {
  if (!currentMembership) return;
  await handleMembershipAction(document.getElementById('unfreeze-button'), 'Unfreezing…', () => rpc('membership_unfreeze', {
    p_membership_id: currentMembership.id,
  }), 'Membership unfrozen.');
}

async function cancelMembership() {
  if (!currentMembership) return;
  if (!confirm(`Cancel ${membershipMember.full_name}'s membership? The member will no longer be able to book.`)) return;
  await handleMembershipAction(document.getElementById('membership-cancel'), 'Cancelling…', () => rpc('membership_cancel', {
    p_membership_id: currentMembership.id,
  }), 'Membership cancelled.');
}
