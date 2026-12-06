import { invokeFunction } from './supabase.js';
import { setButtonBusy, escapeHtml, hideMessage, showMessage } from './ui.js';

const ALPHABET = 'abcdefghjkmnpqrstuvwxyz23456789';

export function randomPassword(length = 10) {
  const numbers = new Uint32Array(length);
  crypto.getRandomValues(numbers);
  return Array.from(numbers, (s) => ALPHABET[s % ALPHABET.length]).join('');
}

let dialog;

function createDialog() {
  dialog = document.createElement('dialog');
  dialog.className = 'dialog';
  dialog.setAttribute('aria-labelledby', 'tp-title');
  dialog.innerHTML = `
    <div class="dialog__title">
      <h2 id="tp-title">Set temporary password</h2>
      <button type="button" class="dialog__close" data-close aria-label="Close">×</button>
    </div>
    <div class="dialog__body">
      <p id="tp-person"></p>
      <div id="tp-message" hidden></div>
      <form id="tp-form" novalidate>
        <div class="field">
          <label for="tp-password">Temporary password</label>
          <div class="input-button">
            <input id="tp-password" name="password" type="text" autocomplete="off" autocapitalize="none" spellcheck="false" minlength="8" required>
            <button type="button" class="button button--secondary button--small" id="tp-generate">Generate new</button>
          </div>
          <div class="hint">At least eight characters. The member will choose their own password at first sign-in.</div>
        </div>
        <button type="submit" class="button button--full">Set temporary password</button>
      </form>
      <div id="tp-result" hidden>
        <p>Temporary password set. Give this password to the member:</p>
        <div class="password-result" id="tp-result-password"></div>
        <p class="muted">The password will not be shown again after this window closes.</p>
        <button type="button" class="button button--full button--secondary" data-close>OK</button>
      </div>
    </div>`;
  document.body.appendChild(dialog);
  dialog.querySelectorAll('[data-close]').forEach((d) => d.addEventListener('click', () => dialog.close()));
  dialog.querySelector('#tp-generate').addEventListener('click', () => {
    dialog.querySelector('#tp-password').value = randomPassword();
  });
}

export function openTemporaryPasswordDialog(member, after) {
  if (!dialog) createDialog();

  const form = dialog.querySelector('#tp-form');
  const message = dialog.querySelector('#tp-message');
  const result = dialog.querySelector('#tp-result');
  dialog.querySelector('#tp-person').innerHTML =
    `<strong>${escapeHtml(member.full_name)}</strong> <span class="muted">(@${escapeHtml(member.username)})</span>`;
  hideMessage(message);
  form.hidden = false;
  result.hidden = true;
  dialog.querySelector('#tp-result-password').textContent = '';
  form.password.value = randomPassword();

  form.onsubmit = async (event) => {
    event.preventDefault();
    hideMessage(message);
    const password = form.password.value.trim();
    if (password.length < 8) return showMessage(message, 'Password must be at least eight characters.');

    const undo = setButtonBusy(form.querySelector('button[type="submit"]'), 'Setting…');
    const response = await invokeFunction('admin-members', { action: 'temporary_password', id: member.id, temporary_password: password });
    if (!response.error) {
      await invokeFunction('admin-members', { action: 'unlock', username: member.username });
    }
    undo();
    if (response.error) return showMessage(message, response.error);

    form.hidden = true;
    dialog.querySelector('#tp-result-password').textContent = password;
    result.hidden = false;
    form.password.value = '';
    if (after) after();
  };

  dialog.showModal();
}
