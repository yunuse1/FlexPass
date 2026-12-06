// The privacy text is public; only signed-in users without privacy consent see the approval form.
const $ = (id) => document.getElementById(id);

try {
  const { supabase } = await import('../supabase.js');
  const { PAGES, takeReturnUrl, getProfile } = await import('../auth.js');
  const { setButtonBusy, hideMessage, showMessage, renderTopMenu } = await import('../ui.js');

  const profile = await getProfile();
  if (profile && profile.active) {
    renderTopMenu(profile, { logoutOnly: !profile.privacy_consent_at });
    if (!profile.privacy_consent_at) {
      $('approval-section').hidden = false;
      const message = $('message');
      $('approval-form').addEventListener('submit', async (event) => {
        event.preventDefault();
        hideMessage(message);
        if (!$('accept-terms').checked) return showMessage(message, 'Please confirm that you have read the privacy notice.');
        const undo = setButtonBusy($('approval-button'), 'Saving…');
        const { error } = await supabase.rpc('accept_privacy_consent', { p_location_consent: $('location-consent').checked });
        undo();
        if (error) return showMessage(message, 'Could not save your approval. Please try again.');
        window.location.replace(takeReturnUrl() ?? PAGES.home);
      });
    }
  }
} catch {
  // The body remains readable when configuration is missing or the session cannot be read.
}
