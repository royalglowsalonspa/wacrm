const assert = require('node:assert/strict');
const { spawn } = require('node:child_process');
const { existsSync } = require('node:fs');
const http = require('node:http');

async function checkStatus(status, expectedExit) {
  const server = http.createServer((_request, response) => {
    response.writeHead(status, status === 302 ? { Location: '/sign-in' } : {});
    response.end();
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  try {
    const env = { ...process.env, PORT: String(server.address().port) };
    const exit = await new Promise((resolve, reject) => {
      const process = spawn('/nodejs/bin/node', ['/app/container-health.cjs'], { env });
      process.once('error', reject);
      process.once('exit', resolve);
    });
    assert.equal(exit, expectedExit, `health probe returned ${exit} on HTTP ${status}`);
  } finally {
    server.close();
  }
}

async function main() {
  assert.equal(existsSync('/bin/busybox'), false);
  assert.equal(existsSync('/bin/sh'), false);
  await checkStatus(200, 0);
  await checkStatus(503, 1);
  await checkStatus(302, 1);
  console.log('Runtime package removal and all readiness checks verified.');
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
