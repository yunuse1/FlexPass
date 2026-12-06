import { guardPage, PAGES } from '../auth.js';
import { setButtonBusy, escapeHtml, renderTopMenu } from '../ui.js';
import { rpc } from '../class-helpers.js';

const me = await guardPage();
const $ = (id) => document.getElementById(id);
let busy = false;

if (me) init();

async function init() {
  renderTopMenu(me);
  $('loading').hidden = true;
  $('content').hidden = false;

  if (me.role !== 'member') {
    $('not-member').hidden = false;
    $('login-card').hidden = true;
    return;
  }

  $('code-form').addEventListener('submit', (event) => {
    event.preventDefault();
    checkIn();
  });
  $('code').addEventListener('input', () => {
    $('code').value = clear($('code').value);
  });

  const urlCode = new URLSearchParams(window.location.search).get('code');
  if (urlCode) {
    $('code').value = clear(urlCode);
    window.history.replaceState(null, '', window.location.pathname);
    if ($('code').value.length === 6) checkIn();
  }
}

const clear = (m) => String(m ?? '').toUpperCase().replace(/[^A-Z0-9]/g, '').slice(0, 8);

function getLocation() {
  return new Promise((resolve) => {
    if (!navigator.geolocation) return resolve({ issue: 'unavailable' });
    navigator.geolocation.getCurrentPosition(
      (p) => resolve({ latitude: p.coords.latitude, longitude: p.coords.longitude, accuracy: p.coords.accuracy }),
      (e) => resolve({ issue: e.code === 1 ? 'denied' : e.code === 3 ? 'timeout' : 'unavailable' }),
      { enableHighAccuracy: true, timeout: 15000, maximumAge: 0 },
    );
  });
}

async function checkIn() {
  if (busy) return;
  const code = clear($('code').value);
  if (code.length !== 6) {
    return showResult({ className: 'rejected', emoji: '⚠️', title: 'Code missing', body: 'Enter the six-digit code or scan the QR code.' });
  }
  busy = true;
  const undo = setButtonBusy($('submit'), 'Getting location…');
  $('result').hidden = true;

  const location = await getLocation();
  const result = await rpc('check_in', {
    p_code: code,
    p_latitude: location.latitude ?? null,
    p_longitude: location.longitude ?? null,
    p_accuracy: location.accuracy ?? null,
  });
  undo();
  busy = false;

  if (result.error) {
    return showResult({ className: 'rejected', emoji: '❌', title: 'Could not check in', body: result.error, repeat: true });
  }
  const s = result.data;
  const classInfo = s.class_name ? `${s.class_name} · ${s.time}` : '';

  if (s.result === 'ok' && s.status === 'on_time') {
    return showResult({ className: 'on_time', emoji: '✅', title: 'Checked in!', body: classInfo, alt: s.message });
  }
  if (s.result === 'ok' && s.status === 'late') {
    return showResult({ className: 'late', emoji: '⏱️', title: 'You are late', body: classInfo, alt: s.message });
  }
  if (s.result === 'ok' && s.status === 'last_minute') {
    return showResult({ className: 'late', emoji: '⏱️', title: 'Last-minute arrival', body: classInfo, alt: s.message });
  }
  if (s.result === 'ok') {
    return showResult({ className: 'walk_in', emoji: '🆓', title: 'Checked in', body: classInfo, alt: s.message });
  }
  if (s.result === 'already') {
    return showResult({ className: 'info', emoji: 'ℹ️', title: 'Already checked in', body: classInfo, alt: s.message });
  }

  let help = '';
  if (s.location_issue && location.issue === 'denied') {
    help = '📍 To enable location, open your browser permissions and allow location access, then try again.';
  } else if (s.location_issue && location.issue) {
    help = '📍 Make sure your phone location setting is on and try again outdoors.';
  }
  return showResult({ className: 'rejected', emoji: '❌', title: 'Could not check in', body: s.message, alt: help, repeat: true });
}

function showResult({ className, emoji, title, body, alt = '', repeat = false }) {
  const box = $('result');
  box.innerHTML = `
    <div class="result-card result-card--${className.replaceAll('_', '-')}" role="${className === 'rejected' ? 'alert' : 'status'}">
      <div class="result-card__emoji" aria-hidden="true">${emoji}</div>
      <h2>${escapeHtml(title)}</h2>
      ${body ? `<p><b>${escapeHtml(body)}</b></p>` : ''}
      ${alt ? `<p>${escapeHtml(alt)}</p>` : ''}
      <div class="button-group" style="justify-content:center">
        ${repeat ? '<button type="button" class="button" id="retry">🔁 Try again</button>' : ''}
        <a class="button" href="${PAGES.myAttendance}">📋 My check-ins</a>
      </div>
    </div>`;
  box.hidden = false;
  box.scrollIntoView({ block: 'nearest', behavior: 'smooth' });
  $('retry')?.addEventListener('click', checkIn);
}
