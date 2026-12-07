// Shared by the tests: a Syphon server in another process, and the directory that finds it.
const { spawn } = require('node:child_process');
const path = require('node:path');
const syphon = require('../..');

const sleep = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

const SERVER_SCRIPT = path.join(__dirname, 'server.cjs');

/** Starts a server named `name` in its own process; `stop()` ends it. */
const startServer = (name) =>
  new Promise((resolve, reject) => {
    const child = spawn(process.execPath, [SERVER_SCRIPT, name], { stdio: ['ignore', 'pipe', 'inherit'] });
    child.once('error', reject);
    child.once('exit', (code) => reject(new Error(`server exited early (${code})`)));
    child.stdout.on('data', (chunk) => {
      if (String(chunk).includes('ready')) {
        child.removeAllListeners('exit');
        resolve({
          name,
          stop: () =>
            new Promise((done) => {
              child.once('exit', done);
              child.kill('SIGTERM');
            }),
        });
      }
    });
  });

/**
 * Starts listening to the directory. Do it before the server starts: the
 * directory announces the servers it sees appear.
 */
const startDirectory = async () => {
  const directory = new syphon.SyphonServerDirectory();
  directory.listen();
  await sleep(500);
  return directory;
};

/** The description of the server called `name`, as the directory announces it. */
const findServer = (name, timeout = 8000) =>
  new Promise((resolve, reject) => {
    const directory = new syphon.SyphonServerDirectory();
    const match = (server) => server.SyphonServerDescriptionNameKey === name;

    const known = directory.servers.find(match);
    if (known) {
      return resolve(known);
    }

    const timer = setTimeout(() => reject(new Error(`server '${name}' not announced`)), timeout);
    directory.on(syphon.SyphonServerDirectoryListenerChannel.SyphonServerAnnounceNotification, (server) => {
      if (match(server)) {
        clearTimeout(timer);
        resolve(server);
      }
    });
    directory.listen();
  });

/** Resolves with the first value `poll` returns that is not undefined. */
const until = async (poll, timeout = 5000) => {
  const end = Date.now() + timeout;
  while (Date.now() < end) {
    const value = poll();
    if (value !== undefined) {
      return value;
    }
    await sleep(10);
  }
  throw new Error('timeout');
};

/** Blocks the thread (and its event loop) for `ms`. */
const block = (ms) => Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, ms);

module.exports = { startServer, startDirectory, findServer, sleep, until, block, syphon };
