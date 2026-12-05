import { SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY } from './config.js';

function loadScript(address) {
  return new Promise((resolve, reject) => {
    if (window.supabase?.createClient) return resolve();
    const script = document.createElement('script');
    script.src = address;
    script.onload = () => resolve();
    script.onerror = () => reject(new Error('Supabase library could not be loaded.'));
    document.head.appendChild(script);
  });
}

if (SUPABASE_URL.includes('REPLACE_ME') || SUPABASE_PUBLISHABLE_KEY.includes('REPLACE_ME')) {
  document.body.innerHTML = '<p style="padding:24px;font:16px/1.5 sans-serif">⚙️ Setup incomplete: <code>public/js/config.js</code> must contain your Supabase project URL and publishable key (see README.md → Setup).</p>';
  throw new Error('config.js is not configured');
}

await loadScript('/vendor/supabase.js');
const { createClient } = window.supabase;

export const supabase = createClient(SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY, {
  auth: {
    persistSession: true,
    autoRefreshToken: true,
    detectSessionInUrl: false,
  },
});

export async function invokeFunction(name, body) {
  try {
    const { data, error } = await supabase.functions.invoke(name, { body: body });
    if (!error) return data ?? {};
    if (error.context && typeof error.context.json === 'function') {
      try {
        const content = await error.context.json();
        if (content?.error) return { error: content.error, status: error.context.status };
      } catch {
      }
    }
    return { error: 'Could not reach the server. Check your connection and try again.' };
  } catch {
    return { error: 'Could not reach the server. Check your connection and try again.' };
  }
}
