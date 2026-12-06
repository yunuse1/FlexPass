import { escapeHtml } from './ui.js';

let dialog;

function create() {
  dialog = document.createElement('dialog');
  dialog.className = 'dialog';
  dialog.setAttribute('aria-labelledby', 'nd-title');
  dialog.innerHTML = `
    <div class="dialog__title">
      <h2 id="nd-title"></h2>
      <button type="button" class="dialog__close" data-dismiss aria-label="Close">×</button>
    </div>
    <div class="dialog__body">
      <p class="muted" id="nd-description"></p>
      <form id="nd-form" novalidate>
        <div class="field">
          <label for="nd-text">Note</label>
          <textarea id="nd-text" maxlength="500" style="min-height:96px"></textarea>
          <div class="hint"><span id="nd-counter">0</span>/<span id="nd-limit">500</span> · <span id="nd-hint"></span></div>
        </div>
        <div class="message message--error" id="nd-error" hidden></div>
        <div class="button-group">
          <button type="submit" class="button" id="nd-submit">Send</button>
          <button type="button" class="button button--secondary" data-dismiss>Cancel</button>
        </div>
      </form>
    </div>`;
  document.body.appendChild(dialog);
  const body = dialog.querySelector('#nd-text');
  body.addEventListener('input', () => {
    dialog.querySelector('#nd-counter').textContent = String(body.value.length);
  });
}

export function requestNote({ title, description = '', hint = '', button = 'Send', required = true, atMost = 500 }) {
  if (!dialog) create();
  dialog.querySelector('#nd-title').textContent = title;
  dialog.querySelector('#nd-description').innerHTML = escapeHtml(description);
  dialog.querySelector('#nd-hint').textContent = hint || (required ? 'At least three characters.' : 'Optional.');
  dialog.querySelector('#nd-submit').textContent = button;
  const body = dialog.querySelector('#nd-text');
  const error = dialog.querySelector('#nd-error');
  body.value = '';
  body.maxLength = atMost;
  dialog.querySelector('#nd-limit').textContent = String(atMost);
  dialog.querySelector('#nd-counter').textContent = '0';
  error.hidden = true;

  return new Promise((resolve) => {
    const finish = (value) => {
      dialog.querySelector('#nd-form').onsubmit = null;
      dialog.querySelectorAll('[data-dismiss]').forEach((btn) => { btn.onclick = null; });
      dialog.onclose = null;
      if (dialog.open) dialog.close();
      resolve(value);
    };
    dialog.querySelector('#nd-form').onsubmit = (event) => {
      event.preventDefault();
      const value = body.value.trim();
      if (required && value.length < 3) {
        error.textContent = 'Enter a short explanation (at least three characters).';
        error.hidden = false;
        return;
      }
      finish(value);
    };
    dialog.querySelectorAll('[data-dismiss]').forEach((btn) => { btn.onclick = () => finish(null); });
    dialog.onclose = () => resolve(null);
    dialog.showModal();
    body.focus();
  });
}
