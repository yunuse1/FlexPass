import { supabase, invokeFunction } from '../supabase.js';
import { guardPage, ROLE_LABELS } from '../auth.js';
import { setButtonBusy, escapeHtml, hideMessage, showMessage, initPasswordToggles, renderTopMenu } from '../ui.js';
import { avatarHtml, PHOTO_BUCKET, loadPhotos, clearPhotoCache, resizeImage } from '../avatar.js';

const MIN_PASSWORD_LENGTH = 8;

const me = await guardPage();
let photoPath = null;
let members = [];

const $ = (id) => document.getElementById(id);

if (me) init();

async function init() {
  renderTopMenu(me);
  initPasswordToggles();

  $('profile-name').textContent = me.full_name;
  $('profile-sub').textContent = `@${me.username} · ${ROLE_LABELS[me.role]}`;

  const { data } = await supabase.from('profiles').select('about, photo_path, privacy_consent_at, location_consent').eq('id', me.id).single();
  photoPath = data?.photo_path ?? null;
  $('about').value = data?.about ?? '';
  updateCounter();
  $('privacy-date').textContent = data?.privacy_consent_at
    ? `Privacy notice approved on ${new Date(data.privacy_consent_at).toLocaleDateString('en-GB', { day: 'numeric', month: 'long', year: 'numeric' })}`
    : 'Privacy notice approval: not yet given';
  $('location-consent').checked = !!data?.location_consent;
  $('location-consent').addEventListener('change', saveLocationConsent);

  $('about').addEventListener('input', updateCounter);
  $('about-form').addEventListener('submit', saveAbout);
  $('photo-select').addEventListener('change', uploadPhoto);
  $('photo-remove').addEventListener('click', removePhoto);
  $('password-form').addEventListener('submit', changePassword);
  $('member-search').addEventListener('input', renderMembers);

  renderLargeAvatar();
  await loadMembers();

  $('loading').hidden = true;
  $('content').hidden = false;
}

function renderLargeAvatar() {
  $('large-avatar').innerHTML = avatarHtml(me.id, me.full_name, 96);
  $('photo-remove').hidden = !photoPath;
  loadPhotos();
}

function updateCounter() {
  $('about-counter').textContent = String($('about').value.length);
}

async function saveAbout(event) {
  event.preventDefault();
  const message = $('about-message');
  hideMessage(message);
  const body = $('about').value.trim().slice(0, 150);
  const undo = setButtonBusy($('about-save'), 'Saving…');
  const { error } = await supabase.from('profiles').update({ about: body || null }).eq('id', me.id);
  undo();
  if (error) return showMessage(message, 'Could not save. Please try again.');
  showMessage(message, '✓ Saved.', 'success');
  await loadMembers();
}

async function saveLocationConsent() {
  const box = $('location-consent');
  const message = $('privacy-message');
  hideMessage(message);
  const requested = box.checked;
  box.disabled = true;
  const { error } = await supabase.rpc('accept_privacy_consent', { p_location_consent: requested });
  box.disabled = false;
  if (error) {
    box.checked = !requested;
    return showMessage(message, 'Could not save your choice. Please try again.');
  }
  showMessage(message, requested ? '✓ Location consent saved.' : '✓ Location consent withdrawn.', 'success');
}

async function uploadPhoto() {
  const file = $('photo-select').files?.[0];
  $('photo-select').value = '';
  if (!file) return;
  const message = $('photo-message');
  hideMessage(message);
  if (!file.type.startsWith('image/')) return showMessage(message, 'Choose a photo.');

  showMessage(message, '📷 Uploading photo…', 'info');
  try {
    const blob = await resizeImage(file);
    const newPath = `${me.id}/${Date.now()}.jpg`;
    const { error: loadError } = await supabase.storage.from(PHOTO_BUCKET)
      .upload(newPath, blob, { contentType: 'image/jpeg', upsert: false });
    if (loadError) throw new Error('Photo could not be uploaded. Please try again.');

    const { error } = await supabase.from('profiles').update({ photo_path: newPath }).eq('id', me.id);
    if (error) {
      await supabase.storage.from(PHOTO_BUCKET).remove([newPath]);
      throw new Error('Photo could not be saved.');
    }
    if (photoPath) await supabase.storage.from(PHOTO_BUCKET).remove([photoPath]);
    photoPath = newPath;
    await refreshPhotos();
    showMessage(message, '✓ Your photo was updated.', 'success');
  } catch (e) {
    showMessage(message, e.message || 'Photo could not be uploaded.');
  }
}

async function removePhoto() {
  if (!photoPath || !confirm('Remove your profile photo?')) return;
  const message = $('photo-message');
  hideMessage(message);
  const undo = setButtonBusy($('photo-remove'), 'Removing…');
  const { error } = await supabase.from('profiles').update({ photo_path: null }).eq('id', me.id);
  if (!error) await supabase.storage.from(PHOTO_BUCKET).remove([photoPath]);
  undo();
  if (error) return showMessage(message, 'Could not remove it. Please try again.');
  photoPath = null;
  await refreshPhotos();
  showMessage(message, 'Your photo was removed.', 'success');
}

async function refreshPhotos() {
  clearPhotoCache();
  window.location.reload();
}

async function changePassword(event) {
  event.preventDefault();
  const form = $('password-form');
  const message = $('password-message');
  hideMessage(message);
  const current = form.current_password.value;
  const newValue = form.new_password.value;
  const repeat = form.new_password_repeat.value;

  if (!current) return showMessage(message, 'Enter your current password.');
  if (newValue.length < MIN_PASSWORD_LENGTH) return showMessage(message, `New password must be at least ${MIN_PASSWORD_LENGTH} characters.`);
  if (newValue !== repeat) return showMessage(message, 'New passwords do not match.');
  if (newValue === current) return showMessage(message, 'New password must differ from your current password.');

  const undo = setButtonBusy(form.querySelector('button[type="submit"]'), 'Saving…');
  const result = await invokeFunction('change-password', { new_password: newValue, current_password: current });
  undo();
  if (result.error) return showMessage(message, result.error);
  form.reset();
  showMessage(message, '✓ Your password was changed.', 'success');
}

async function loadMembers() {
  const { data, error } = await supabase.rpc('facility_members');
  if (error) {
    $('member-list').innerHTML = '<li class="muted">Members could not be loaded.</li>';
    return;
  }
  members = data ?? [];
  $('members-title').textContent = `👥 Members (${members.length})`;
  renderMembers();
}

function renderMembers() {
  const searched = $('member-search').value.trim().toLocaleLowerCase('en-GB');
  const visible = members.filter((u) => !searched || u.full_name.toLocaleLowerCase('en-GB').includes(searched));
  $('member-list').innerHTML = visible.length === 0
    ? '<li class="muted">No matching members.</li>'
    : visible.map((u) => `
      <li>
        ${avatarHtml(u.id, u.full_name, 44)}
        <div class="member-directory__info">
          <div class="member-directory__name">${escapeHtml(u.full_name)}${u.id === me.id ? ' <span class="muted">(sen)</span>' : ''}
            ${u.role === 'instructor' ? '<span class="label label--instructor">Instructor</span>' : u.role === 'admin' ? '<span class="label label--admin">Administrator</span>' : ''}</div>
          ${u.phone ? `<a href="tel:${escapeHtml(u.phone.replace(/[^\d+]/g, ''))}">📞 ${escapeHtml(u.phone)}</a>` : '<span class="muted">No phone</span>'}
          ${u.about ? `<div class="member-directory__about">${escapeHtml(u.about)}</div>` : ''}
        </div>
      </li>`).join('');
}
