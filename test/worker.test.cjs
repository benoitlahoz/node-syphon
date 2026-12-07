const { test, describe, before, after } = require('node:test');
const assert = require('node:assert/strict');
const { spawnSync } = require('node:child_process');
const path = require('node:path');
const { startServer, startDirectory, findServer, syphon } = require('./helpers/index.cjs');

const LIFECYCLE = path.join(__dirname, 'helpers', 'worker-lifecycle.cjs');

// Node unloads an addon when the last environment that uses it goes away. Here the worker is the only one, so what
// Syphon and Metal left for that thread to release must not need code that is gone.
describe('A worker that ends while receiving', () => {
  let server;
  let description;

  before(async () => {
    await startDirectory();
    server = await startServer(`node-syphon-test-worker-${process.pid}`);
    description = await findServer(server.name);
    new syphon.SyphonServerDirectory().dispose();
  });

  after(() => server.stop());

  for (const ending of ['terminate', 'exit']) {
    test(`holds a client (${ending})`, () => {
      for (let i = 0; i < 3; i++) {
        const result = spawnSync(process.execPath, [LIFECYCLE, 'client', ending, JSON.stringify(description)], {
          timeout: 20000,
          encoding: 'utf8',
        });
        assert.equal(result.status, 0, `run ${i}: status ${result.status}, signal ${result.signal}\n${result.stderr}`);
        assert.match(result.stdout, /done/);
      }
    });

    test(`holds the directory and a client (${ending})`, () => {
      for (let i = 0; i < 3; i++) {
        const result = spawnSync(process.execPath, [LIFECYCLE, 'directory-and-client', ending], {
          timeout: 20000,
          encoding: 'utf8',
        });
        assert.equal(result.status, 0, `run ${i}: status ${result.status}, signal ${result.signal}\n${result.stderr}`);
        assert.match(result.stdout, /done/);
      }
    });
  }
});
