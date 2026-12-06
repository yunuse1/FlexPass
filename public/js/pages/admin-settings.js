/* global qrcode */
import { supabase } from '../supabase.js';
import { guardPage } from '../auth.js';
import { setButtonBusy, escapeHtml, hideMessage, showMessage, showPageNotice, renderTopMenu } from '../ui.js';
import { cancellationRuleText, rpc, formatTime } from '../class-helpers.js';
import { SITE_URL } from '../config.js';
import { BRAND, getFacility, loadFacility } from '../brand.js';

const me = await guardPage({ roles: ['instructor', 'admin'] });
const $ = (id) => document.getElementById(id);

if (me) init();

async function init() {
  renderTopMenu(me);
  const isAdmin = me.role === 'admin';
  document.querySelectorAll('[data-admin-only]').forEach((el) => { el.hidden = !isAdmin; });

  const { data, error } = await supabase
    .from('settings')
    .select('cancel_days_before, cancel_cutoff_time, whatsapp_link, checkin_opens_min_before, on_time_min_before, checkin_closes_min_after, location_check, facility_latitude, facility_longitude, location_radius_m, location_accuracy_m, facility_name, facility_type')
    .maybeSingle();
  if (error || !data) {
    showPageNotice('Settings could not be loaded.', 'error');
  } else {
    $('facility-name').value = data.facility_name || BRAND.name;
    $('facility-type').value = data.facility_type || 'studio';
    document.querySelector('.poster__title').textContent = `${BRAND.logo} ${data.facility_name || BRAND.name}`;
    document.querySelector('.poster__sub').textContent = `${data.facility_name || BRAND.name} · CHECK-IN`;
    $('f-opens-before').value = data.checkin_opens_min_before;
    $('f-on-time-before').value = data.on_time_min_before;
    $('f-closes-after').value = data.checkin_closes_min_after;
    $('f-location-enabled').checked = data.location_check;
    $('f-latitude').value = data.facility_latitude ?? '';
    $('f-longitude').value = data.facility_longitude ?? '';
    $('f-radius').value = data.location_radius_m;
    $('f-accuracy').value = data.location_accuracy_m;
    $('f-days-before').value = data.cancel_days_before;
    $('f-time').value = formatTime(data.cancel_cutoff_time);
    $('f-whatsapp').value = data.whatsapp_link ?? '';
  }

  attendanceExample();
  cancellationExample();
  ['f-opens-before', 'f-on-time-before', 'f-closes-after'].forEach((id) => $(id).addEventListener('input', attendanceExample));
  $('f-days-before').addEventListener('input', cancellationExample);
  $('f-time').addEventListener('input', cancellationExample);
  $('attendance-form').addEventListener('submit', saveAttendance);
  $('penalty-section').addEventListener('submit', saveType);
  $('penalty-new-form').addEventListener('submit', addType);
  loadPenaltyTypes();
  if (isAdmin) {
    $('facility-form').addEventListener('submit', saveFacility);
    $('class-type-form').addEventListener('submit', addClassType);
    $('class-types-list').addEventListener('submit', saveClassType);
    loadClassTypes();
  }
  $('location-form').addEventListener('submit', saveLocation);
  $('settings-form').addEventListener('submit', saveGeneralSettings);
  $('get-my-location').addEventListener('click', getMyLocation);

  $('qr-section').addEventListener('toggle', () => {
    if ($('qr-section').open && !qrLoaded) loadQr();
  });
  $('print').addEventListener('click', () => window.print());
  $('copy').addEventListener('click', copyLink);
  $('code-regenerate').addEventListener('click', refreshCode);

  const target = window.location.hash.replace('#', '');
  const section = { qr: 'qr-section', location: 'location-section', cancellation: 'cancel-section', attendance: 'attendance-section', penalty: 'penalty-section' }[target];
  if (section && !$(section).hidden) $(section).open = true;

  $('loading').hidden = true;
  $('content').hidden = false;
}

async function saveFacility(event) {
  event.preventDefault();
  const name = $('facility-name').value.trim();
  const type = $('facility-type').value;
  if (!name) return showPageNotice('Enter a facility name.', 'error');
  const { error } = await supabase.from('settings').update({ facility_name: name, facility_type: type }).eq('id', true);
  if (error) return showPageNotice(error.message, 'error');
  const typeChanged = getFacility().type !== type;
  await loadFacility();
  if (typeChanged) return window.location.reload();
  document.querySelector('.poster__title').textContent = `${BRAND.logo} ${name}`;
  document.querySelector('.poster__sub').textContent = `${name} · CHECK-IN`;
  showPageNotice('Facility saved.');
}

async function loadClassTypes() {
  const { data, error } = await supabase.from('class_types').select('id, name, emoji, color, active, sort').order('sort').order('name');
  if (error) return showPageNotice('Class types could not be loaded.', 'error');
  $('class-types-list').innerHTML = (data ?? []).map((type) => `
    <form class="penalty-type" data-class-id="${type.id}">
      <div class="field"><label>Name <input name="name" type="text" maxlength="80" required value="${escapeHtml(type.name)}"></label></div>
      <div class="two-column">
        <div class="field"><label>Symbol <input name="emoji" type="text" maxlength="16" required value="${escapeHtml(type.emoji)}"></label></div>
        <div class="field"><label>Color <input name="color" type="color" value="${escapeHtml(type.color)}"></label></div>
      </div>
      <label class="approval-box"><input name="active" type="checkbox" ${type.active ? 'checked' : ''}> Active</label>
      <button class="button button--secondary button--small" type="submit">Save</button>
    </form>`).join('') || '<p class="muted">No class types yet.</p>';
}

async function addClassType(event) {
  event.preventDefault();
  const { error } = await supabase.from('class_types').insert({
    name: $('class-type-name').value.trim(), emoji: $('class-type-emoji').value.trim(), color: $('class-type-color').value,
  });
  if (error) return showPageNotice(error.message, 'error');
  $('class-type-form').reset();
  showPageNotice('Class type added.');
  loadClassTypes();
}

async function saveClassType(event) {
  const form = event.target.closest('form[data-class-id]');
  if (!form) return;
  event.preventDefault();
  const { error } = await supabase.from('class_types').update({
    name: form.elements.name.value.trim(), emoji: form.elements.emoji.value.trim(),
    color: form.elements.color.value, active: form.elements.active.checked,
  }).eq('id', form.dataset.classId);
  if (error) return showPageNotice(error.message, 'error');
  showPageNotice('Class type saved.');
  loadClassTypes();
}

function attendanceExample() {
  const once = Number($('f-opens-before').value || 0);
  const early = Number($('f-on-time-before').value || 0);
  const late = Number($('f-closes-after').value || 0);
  const time = (min) => {
    const total = 8 * 60 + min;
    return `${Math.floor(total / 60)}:${String(((total % 60) + 60) % 60).padStart(2, '0')}`;
  };
  $('example-attendance').textContent =
    `Example, 08:00 class: ${time(-once)}–${time(-early)} on time · ${time(-early)}–8:00 last minute · 8:00–${time(late)} late · then closed.`;
}

async function saveAttendance(event) {
  event.preventDefault();
  hideMessage($('page-message'));
  const count = (id) => Number($(id).value);
  const fields = ['f-opens-before', 'f-on-time-before', 'f-closes-after'];
  if (fields.some((id) => $(id).value === '' || !Number.isInteger(count(id)))) {
    return showPageNotice('Enter whole numbers in every field.', 'error');
  }
  const undo = setButtonBusy($('attendance-save'), 'Saving…');
  const { error } = await rpc('save_attendance_settings', {
    p_opens_min_before: count('f-opens-before'), p_on_time_min_before: count('f-on-time-before'), p_closes_min_after: count('f-closes-after'),
  });
  undo();
  if (error) return showPageNotice(error, 'error');
  showPageNotice('✓ Check-in rules saved. They apply to future check-ins.');
}

const TYPE_DESCRIPTION = {
  last_minute: 'When check-in is made shortly before class starts',
  late: 'When check-in is made after class starts, before closing',
  no_show: 'When a booked member does not check in',
  cancellation: 'When an on-time cancellation request is approved with a penalty',
  late_cancellation: 'When a late cancellation is approved with a penalty, or a weekly booking is left late',
};

async function loadPenaltyTypes() {
  const { data, error } = await supabase
    .from('penalty_types')
    .select('code, name, points, sanction, automatic, active')
    .order('sort');
  if (error) return showPageNotice('Penalty types could not be loaded.', 'error');
  $('penalty-automatic').innerHTML = data.filter((term) => term.automatic).map(typeForm).join('');
  const manual = data.filter((term) => !term.automatic);
  $('penalty-manual').innerHTML = manual.length ? manual.map(typeForm).join('') : '<p class="muted">None yet.</p>';
}

function typeForm(term) {
  const identity = `type-${term.code}`;
  return `
    <form class="penalty-type" data-code="${escapeHtml(term.code)}" novalidate>
      <div class="field">
        <label for="${identity}-name">Name</label>
        <input id="${identity}-name" name="name" maxlength="80" value="${escapeHtml(term.name)}" ${term.automatic ? 'readonly' : ''} required>
        ${term.automatic ? `<div class="hint">${escapeHtml(TYPE_DESCRIPTION[term.code] ?? '')}</div>` : ''}
      </div>
      <div class="two-column">
        <div class="field">
          <label for="${identity}-points">Points</label>
          <input id="${identity}-points" name="points" type="number" min="${term.automatic ? 0 : 1}" max="100" inputmode="numeric" value="${term.points}" required>
        </div>
        <div class="field">
          <label for="${identity}-sanction">Consequence</label>
          <input id="${identity}-sanction" name="sanction" maxlength="200" value="${escapeHtml(term.sanction ?? '')}" placeholder="(none)">
        </div>
      </div>
      ${term.automatic ? '' : `<label class="approval-box"><input type="checkbox" name="active" ${term.active ? 'checked' : ''}> Show in the Add points list</label>`}
      <button type="submit" class="button button--secondary button--small">Save</button>
    </form>`;
}

async function saveType(event) {
  const form = event.target.closest('form.penalty-type[data-code]');
  if (!form) return;
  event.preventDefault();
  hideMessage($('page-message'));
  const points = Number(form.points.value);
  if (form.points.value === '' || !Number.isInteger(points)) return showPageNotice('Points must be a whole number.', 'error');
  const undo = setButtonBusy(form.querySelector('button[type="submit"]'), 'Saving…');
  const { error } = await rpc('update_penalty_type', {
    p_code: form.dataset.code,
    p_name: form.elements.namedItem('name').value,
    p_points: points,
    p_sanction: form.sanction.value,
    p_active: form.active ? form.active.checked : true,
  });
  undo();
  if (error) return showPageNotice(error, 'error');
  showPageNotice('✓ Saved. Changes apply to future penalties.');
  await loadPenaltyTypes();
}

async function addType(event) {
  event.preventDefault();
  hideMessage($('page-message'));
  const form = $('penalty-new-form');
  const points = Number(form.points.value);
  if (form.points.value === '' || !Number.isInteger(points)) return showPageNotice('Points must be a whole number.', 'error');
  const undo = setButtonBusy($('new-add'), 'Adding…');
  const { error } = await rpc('add_penalty_type', { p_name: form.elements.namedItem('name').value, p_points: points, p_sanction: form.sanction.value });
  undo();
  if (error) return showPageNotice(error, 'error');
  form.reset();
  showPageNotice('✓ Penalty type added.');
  await loadPenaltyTypes();
}

// ---------- Location (admin) ----------
function getMyLocation() {
  const message = $('location-message');
  hideMessage(message);
  if (!navigator.geolocation) return showMessage(message, 'This browser does not support location.');
  const undo = setButtonBusy($('get-my-location'), 'Getting location…');
  navigator.geolocation.getCurrentPosition(
    (p) => {
      undo();
      $('f-latitude').value = p.coords.latitude.toFixed(6);
      $('f-longitude').value = p.coords.longitude.toFixed(6);
      showMessage(message, `📌 Location found (±${Math.round(p.coords.accuracy)} m). Remember to save.`, 'success');
    },
    () => {
      undo();
      showMessage(message, 'Could not get your location. Enable location access and try again.');
    },
    { enableHighAccuracy: true, timeout: 15000, maximumAge: 0 },
  );
}

async function saveLocation(event) {
  event.preventDefault();
  const message = $('location-message');
  hideMessage(message);
  const decimal = (v) => (String(v).trim() === '' ? null : Number(String(v).replace(',', '.')));
  const latitude = decimal($('f-latitude').value);
  const longitude = decimal($('f-longitude').value);
  const expanded = $('f-location-enabled').checked;
  const radius = Number($('f-radius').value);
  const accuracy = Number($('f-accuracy').value);

  if ((latitude !== null && !(latitude >= -90 && latitude <= 90)) || (longitude !== null && !(longitude >= -180 && longitude <= 180))) {
    return showMessage(message, 'Invalid coordinates. Latitude must be −90 to 90 and longitude −180 to 180.');
  }
  if (expanded && (latitude === null || longitude === null)) {
    return showMessage(message, 'Enter the facility coordinates before enabling location checks.');
  }
  if (!Number.isInteger(radius) || radius < 20 || radius > 5000 || !Number.isInteger(accuracy) || accuracy < 20 || accuracy > 5000) {
    return showMessage(message, 'Distance and accuracy must be between 20 and 5000 metres.');
  }
  const undo = setButtonBusy($('location-save'), 'Saving…');
  const { error } = await supabase.from('settings')
    .update({ location_check: expanded, facility_latitude: latitude, facility_longitude: longitude, location_radius_m: radius, location_accuracy_m: accuracy })
    .eq('id', true);
  undo();
  if (error) return showMessage(message, 'Could not save. Check the details and try again.');
  showMessage(message, expanded ? '✓ Saved. Location check is on.' : '✓ Saved. Location check is off.', 'success');
}

let qrLoaded = false;
let qrUrl = '';

async function loadQr() {
  const { data, error } = await rpc('get_qr_code');
  if (error) return showPageNotice(error, 'error');
  qrLoaded = true;
  renderPoster(data);
}

function renderPoster(code) {
  qrUrl = `${SITE_URL || window.location.origin}/check-in.html?code=${code}`;
  const qr = qrcode(0, 'M');
  qr.addData(qrUrl);
  qr.make();
  $('qr').innerHTML = qr.createSvgTag({ cellSize: 6, margin: 2, scalable: true });
  $('code').textContent = code;
  $('address').textContent = qrUrl.replace(/\?code=.*/, '');
}

async function copyLink() {
  try {
    await navigator.clipboard.writeText(qrUrl);
    showPageNotice('🔗 Link copied.');
  } catch {
    showPageNotice(`Could not copy. Link: ${qrUrl}`, 'warning');
  }
}

async function refreshCode() {
  if (!confirm('Generate a new code? Existing posters will stop working immediately.')) return;
  const undo = setButtonBusy($('code-regenerate'), 'Generating…');
  const { data, error } = await rpc('regenerate_qr_code');
  undo();
  if (error) return showPageNotice(error, 'error');
  renderPoster(data);
  showPageNotice('✓ New code generated. Print and display a new poster.');
}

function cancellationExample() {
  const weekday = Number($('f-days-before').value || 0);
  const time = $('f-time').value || '20:00';
  $('example').textContent =
    `A member can cancel until ${cancellationRuleText({ cancel_days_before: weekday, cancel_cutoff_time: time })}.`;
}

async function saveGeneralSettings(event) {
  event.preventDefault();
  hideMessage($('page-message'));
  const weekday = Number($('f-days-before').value);
  const time = $('f-time').value;
  const link = $('f-whatsapp').value.trim();

  if (!Number.isInteger(weekday) || weekday < 0 || weekday > 14) return showPageNotice('Days must be between 0 and 14.', 'error');
  if (!time) return showPageNotice('Enter a time.', 'error');
  if (link && !/^https:\/\/\S+$/.test(link)) return showPageNotice('WhatsApp link must start with https://.', 'error');

  const undo = setButtonBusy($('save'), 'Saving…');
  const { error } = await supabase
    .from('settings')
    .update({ cancel_days_before: weekday, cancel_cutoff_time: time, whatsapp_link: link || null })
    .eq('id', true);
  undo();
  if (error) return showPageNotice('Settings could not be saved.', 'error');
  showPageNotice('✓ Settings saved.');
}
