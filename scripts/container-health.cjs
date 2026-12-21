const origin = new URL('http://127.0.0.1');
origin.port = process.env.PORT || '3000';

fetch(new URL('/api/health', origin), {
  redirect: 'error',
  // The API may spend 6.2s on its bounded database probe, plus local overhead.
  signal: AbortSignal.timeout(8_000),
}).then(
  (response) => process.exit(response.ok ? 0 : 1),
  () => process.exit(1),
);
