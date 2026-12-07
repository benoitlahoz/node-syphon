const { test, describe, before, after } = require('node:test');
const assert = require('node:assert/strict');
const { startServer, startDirectory, findServer, sleep, until, block, syphon } = require('./helpers/index.cjs');

describe('SyphonOpenGLClient', () => {
  let server;
  let description;

  before(async () => {
    await startDirectory();
    server = await startServer(`node-syphon-test-gl-${process.pid}`);
    description = await findServer(server.name);
  });

  after(async () => {
    new syphon.SyphonServerDirectory().dispose();
    await server.stop();
  });

  test('delivers the pixels of a frame', async () => {
    const client = new syphon.SyphonOpenGLClient(description);
    try {
      let frame;
      client.on('data', (received) => (frame ??= received));
      await until(() => frame);

      assert.equal(frame.width, 64);
      assert.equal(frame.height, 48);
      assert.equal(frame.buffer.length, 64 * 48 * 4);

      // Whatever the orientation, the four colored corners are all there.
      const colors = new Set();
      for (let i = 0; i < frame.buffer.length; i += 4) {
        colors.add(`${frame.buffer[i]},${frame.buffer[i + 1]},${frame.buffer[i + 2]}`);
      }
      for (const color of ['255,0,0', '0,255,0', '0,0,255', '255,255,255']) {
        assert.ok(colors.has(color), `${color} is in the picture`);
      }
    } finally {
      client.dispose();
    }
  });

  test('keeps only the latest frame while JS is busy', async () => {
    const client = new syphon.SyphonOpenGLClient(description);
    try {
      const frames = [];
      client.on('data', (frame) => frames.push(frame));
      await until(() => (frames.length > 0 ? true : undefined));
      await sleep(50);

      frames.length = 0;
      block(500);
      await new Promise((resolve) => setImmediate(resolve));

      assert.ok(frames.length >= 1);
      assert.ok(frames.length <= 2, `older frames are dropped, got ${frames.length}`);
    } finally {
      client.dispose();
    }
  });

  test('stops calling back once disposed, and dispose can be repeated', async () => {
    const client = new syphon.SyphonOpenGLClient(description);
    let count = 0;
    client.on('data', () => count++);
    await until(() => (count > 2 ? true : undefined));

    client.dispose();
    client.dispose();
    const after = count; // Nothing queued before it may arrive after.
    await sleep(350);

    assert.equal(count, after);
  });

  test('can remove a listener it never had', () => {
    const client = new syphon.SyphonOpenGLClient(description);
    try {
      client.off('data', () => {});
    } finally {
      client.dispose();
    }
  });

  test('survives being created and disposed while frames arrive', async () => {
    let received = 0;
    for (let i = 0; i < 20; i++) {
      const client = new syphon.SyphonOpenGLClient(description);
      client.on('data', () => received++);
      await sleep(40 + (i % 4) * 25);
      client.dispose();
    }
    assert.ok(received > 0);
  });
});
