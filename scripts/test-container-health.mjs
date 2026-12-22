import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { existsSync } from 'node:fs';
import http from 'node:http';

async function checkStatus(status, expectedExit, responseDelayMs = 0) {
  const server = http.createServer((_request, response) => {
    const send = () => {
      response.writeHead(status, status === 302 ? { Location: '/sign-in' } : {});
      response.end();
    };
    if (responseDelayMs) setTimeout(send, responseDelayMs);
    else send();
  });
  await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
  try {
    const env = { ...process.env, PORT: String(server.address().port) };
    const exit = await new Promise((resolve, reject) => {
      const child = spawn(process.execPath, ['/app/container-health.cjs'], { env });
      child.once('error', reject);
      child.once('exit', resolve);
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
  await checkStatus(200, 0, 4_200);
  await checkStatus(503, 1);
  await checkStatus(302, 1);
  console.log('Runtime package removal and all readiness checks verified.');
}

main().catch((error) => {
  console.error(error);
  process.exitCode = 1;
});
