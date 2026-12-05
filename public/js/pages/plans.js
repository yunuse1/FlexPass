import { supabase } from '../supabase.js';
import { guardPage } from '../auth.js';
import { setButtonBusy, escapeHtml, hideMessage, showMessage, renderTopMenu } from '../ui.js';
import { rpc } from '../class-helpers.js';
import { formatMoney, PLAN_KIND_LABELS } from '../membership-helpers.js';

const me = await guardPage({ admin: true });
const $ = (id) => document.getElementById(id);

let plans = [];
let editing = null;

const dialog = $('plan-dialog');
const form = $('plan-form');
const formMessage = $('plan-message');
const pageMessage = $('page-message');

if (me) init();

async function init() {
  await renderTopMenu(me);
  dialog.querySelector('[data-close]').addEventListener('click', () => dialog.close());
  $('new-plan').addEventListener('click', () => openDialog(null));
  form.kind.addEventListener('change', applyType);
  form.addEventListener('submit', save);
  $('plan-list').addEventListener('click', (event) => {
    const button = event.target.closest('button[data-id]');
    const plan = button && plans.find((p) => p.id === button.dataset.id);
    if (plan) openDialog(plan);
  });
  await load();
  $('loading').hidden = true;
  $('content').hidden = false;
}

async function load() {
  const { data, error } = await supabase
    .from('membership_plans')
    .select('id, name, kind, duration_days, credits, price, max_freeze_days, active, sort')
    .order('sort')
    .order('name');
  if (error) {
    showMessage(pageMessage, 'Plans could not be loaded. Refresh and try again.');
    return;
  }
  plans = data;
  renderList();
}

function renderList() {
  const list = $('plan-list');
  if (!plans.length) {
    list.innerHTML = '<li class="empty-list">No plans yet. Use + New plan to add one.</li>';
    return;
  }
  list.innerHTML = plans.map((p) => `
    <li class="list-item ${p.active ? '' : 'list-item--inactive'}">
      <div class="list-item__top">
        <div>
          <div class="list-item__name">${escapeHtml(p.name)}</div>
          <div class="list-item__sub">
            ${escapeHtml(PLAN_KIND_LABELS[p.kind] ?? p.kind)}${p.credits ? ` · ${p.credits} credit${p.credits === 1 ? '' : 's'}` : ''}
            · ${p.duration_days} day${p.duration_days === 1 ? '' : 's'} · ${escapeHtml(formatMoney(p.price))}
            · freeze up to ${p.max_freeze_days} day${p.max_freeze_days === 1 ? '' : 's'}
          </div>
        </div>
        <div class="labels">
          <span class="label ${p.active ? 'label--success' : 'label--inactive'}">${p.active ? 'Active' : 'Inactive'}</span>
        </div>
      </div>
      <div class="button-group"><button type="button" class="button button--small" data-id="${p.id}">Edit</button></div>
    </li>`).join('');
}

function applyType() {
  const kind = form.kind.value;
  $('credit-field').hidden = kind === 'unlimited';
  form.credits.readOnly = kind === 'drop_in';
  if (kind === 'drop_in') form.credits.value = '1';
  if (kind === 'unlimited') form.credits.value = '';
}

function openDialog(plan) {
  editing = plan;
  hideMessage(formMessage);
  form.reset();
  $('plan-title').textContent = plan ? 'Edit plan' : 'New plan';
  if (plan) {
    form.elements.name.value = plan.name;
    form.kind.value = plan.kind;
    form.duration_days.value = plan.duration_days;
    form.credits.value = plan.credits ?? '';
    form.price.value = plan.price;
    form.max_freeze_days.value = plan.max_freeze_days;
    form.sort.value = plan.sort;
    form.active.checked = plan.active;
  } else {
    form.kind.value = 'unlimited';
    form.duration_days.value = '30';
    form.price.value = '0';
    form.max_freeze_days.value = '0';
    form.sort.value = String((plans.at(-1)?.sort ?? 0) + 10);
    form.active.checked = true;
  }
  applyType();
  dialog.showModal();
}

async function save(event) {
  event.preventDefault();
  hideMessage(formMessage);
  const kind = form.kind.value;
  const name = form.elements.name.value.trim();
  const duration = Number(form.duration_days.value);
  const price = Number(form.price.value);
  const freeze = Number(form.max_freeze_days.value);
  const sort = Number(form.sort.value);
  let credit = null;
  if (kind === 'pack') credit = Number(form.credits.value);
  if (kind === 'drop_in') credit = 1;

  if (!name) return showMessage(formMessage, 'Name is required.');
  if (!Number.isInteger(duration) || duration < 1) return showMessage(formMessage, 'Duration must be at least 1 day.');
  if (kind === 'pack' && (!Number.isInteger(credit) || credit < 1)) {
    return showMessage(formMessage, 'A pack needs at least 1 credit.');
  }
  if (form.price.value === '' || !(price >= 0)) return showMessage(formMessage, 'Price must be 0 or more.');
  if (!Number.isInteger(freeze) || freeze < 0) return showMessage(formMessage, 'Max freeze days must be 0 or more.');
  if (form.sort.value === '' || !Number.isInteger(sort)) return showMessage(formMessage, 'Sort order must be a whole number.');

  const undo = setButtonBusy($('plan-save'), 'Saving…');
  const result = await rpc('plan_save', {
    p_id: editing?.id ?? null,
    p_name: name,
    p_kind: kind,
    p_duration_days: duration,
    p_credits: credit,
    p_price: price,
    p_max_freeze_days: freeze,
    p_active: form.active.checked,
    p_sort: sort,
  });
  undo();
  if (result.error) return showMessage(formMessage, result.error);
  dialog.close();
  showMessage(pageMessage, 'Plan saved.', 'success');
  await load();
}
