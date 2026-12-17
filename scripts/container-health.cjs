const origin = new URL('http://127.0.0.1');
origin.port = process.env.PORT || '3000';

fetch(new URL('/api/health', origin), {
  redirect: 'error',
  signal: AbortSignal.timeout(4_000),
}).then(
  (response) => process.exit(response.ok ? 0 : 1),
  () => process.exit(1),
);
