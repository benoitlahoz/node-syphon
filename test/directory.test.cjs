const { test, describe } = require('node:test');
const assert = require('node:assert/strict');
const { spawn, spawnSync } = require('node:child_process');
const path = require('node:path');
const { startServer, startDirectory, until, syphon } = require('./helpers/index.cjs');

const helper = (name) => path.join(__dirname, 'helpers', name);

describe('Server directory', () => {
  test('announces and retires servers', async () => {
    const directory = await startDirectory();
    try {
      const events = [];
      directory.on(syphon.SyphonServerDirectoryListenerChannel.SyphonServerAnnounceNotification, (server) =>
        events.push(['announce', server.SyphonServerDescriptionNameKey])
      );
      directory.on(syphon.SyphonServerDirectoryListenerChannel.SyphonServerRetireNotification, (server) =>
        events.push(['retire', server.SyphonServerDescriptionNameKey])
      );

      const name = `node-syphon-test-directory-${process.pid}`;
      const server = await startServer(name);
      await until(() => (events.some(([type, n]) => type === 'announce' && n === name) ? true : undefined));
      assert.ok(directory.servers.some((s) => s.SyphonServerDescriptionNameKey === name));

      await server.stop();
      await until(() => (events.some(([type, n]) => type === 'retire' && n === name) ? true : undefined));
      assert.ok(!directory.servers.some((s) => s.SyphonServerDescriptionNameKey === name));
    } finally {
      directory.dispose();
    }
  });

  test('lets the process end once disposed', () => {
    // A script that listens, then disposes: if anything kept the event loop alive it would never return.
    const script = `
      const { SyphonServerDirectory } = require(${JSON.stringify(path.join(__dirname, '..'))});
      const directory = new SyphonServerDirectory();
      directory.listen();
      setTimeout(() => directory.dispose(), 300);
    `;
    const result = spawnSync(process.execPath, ['-e', script], { timeout: 10000 });
    assert.equal(result.status, 0, `status ${result.status}, signal ${result.signal}`);
  });

  test('does not outlive a parent that is killed', async () => {
    const owner = spawn(process.execPath, [helper('directory-owner.cjs')], { stdio: ['ignore', 'pipe', 'inherit'] });
    const pid = await new Promise((resolve, reject) => {
      owner.once('error', reject);
      owner.stdout.on('data', (chunk) => {
        const match = /pid (\d+)/.exec(String(chunk));
        if (match) resolve(Number(match[1]));
      });
    });
    const alive = () => {
      try {
        process.kill(pid, 0);
        return true;
      } catch {
        return false;
      }
    };

    try {
      assert.ok(alive(), 'the directory process runs');
      owner.kill('SIGKILL'); // No chance to clean up.
      await until(() => (alive() ? undefined : true), 5000);
    } finally {
      if (alive()) process.kill(pid, 'SIGKILL');
    }
  });
});
