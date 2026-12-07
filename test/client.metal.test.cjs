const { test, describe, before, after } = require('node:test');
const assert = require('node:assert/strict');
const { startServer, startDirectory, findServer, sleep, until, block, syphon } = require('./helpers/index.cjs');

describe('SyphonMetalClient', () => {
  let server;
  let description;

  before(async () => {
    await startDirectory();
    server = await startServer(`node-syphon-test-metal-${process.pid}`);
    description = await findServer(server.name);
  });

  after(async () => {
    new syphon.SyphonServerDirectory().dispose();
    await server.stop();
  });

  test('delivers the pixels of a frame as RGBA', async () => {
    const client = new syphon.SyphonMetalClient(description);
    try {
      let frame;
      client.on('data', (received) => (frame ??= received));
      await until(() => frame);

      assert.equal(frame.width, 64);
      assert.equal(frame.height, 48);
      assert.equal(frame.buffer.length, 64 * 48 * 4);

      const pixel = (x, y) => [...frame.buffer.subarray((y * 64 + x) * 4, (y * 64 + x) * 4 + 4)];
      assert.deepEqual(pixel(2, 2), [255, 0, 0, 255], 'top left is red');
      assert.deepEqual(pixel(61, 2), [0, 255, 0, 255], 'top right is green');
      assert.deepEqual(pixel(2, 45), [0, 0, 255, 255], 'bottom left is blue');
      assert.deepEqual(pixel(61, 45), [255, 255, 255, 255], 'bottom right is white');
    } finally {
      client.dispose();
    }
  });

  test('delivers a texture handle, once per frame number', async () => {
    const client = new syphon.SyphonMetalClient(description);
    try {
      const textures = [];
      client.on('texture', (texture) => {
        textures.push({ ...texture });
        texture.release();
      });
      await until(() => (textures.length >= 5 ? true : undefined));

      for (const texture of textures) {
        assert.equal(texture.width, 64);
        assert.equal(texture.height, 48);
        assert.equal(texture.pixelFormat, 'bgra');
        assert.equal(texture.surface.length, 8, 'a pointer');
      }
      const numbers = textures.map((texture) => texture.frameCount);
      assert.deepEqual(numbers, [...new Set(numbers)].sort((a, b) => a - b), 'increasing, never twice');
    } finally {
      client.dispose();
    }
  });

  test('release is idempotent and ignores unknown frames', async () => {
    const client = new syphon.SyphonMetalClient(description);
    try {
      let texture;
      client.on('texture', (received) => (texture ??= received));
      await until(() => texture);

      texture.release();
      texture.release();
      client.releaseTexture?.(123456);
    } finally {
      client.dispose();
    }
  });

  test('keeps only the latest frame while JS is busy', async () => {
    const client = new syphon.SyphonMetalClient(description);
    try {
      const textures = [];
      client.on('texture', (texture) => {
        textures.push({ frameCount: texture.frameCount });
        texture.release();
      });
      await until(() => (textures.length > 0 ? true : undefined));
      await sleep(50);
      const last = textures[textures.length - 1].frameCount;

      // About 15 frames are published while the event loop is stuck.
      textures.length = 0;
      block(500);
      await new Promise((resolve) => setImmediate(resolve));

      assert.ok(textures.length >= 1, 'the latest one arrives');
      assert.ok(textures.length <= 2, `older frames are dropped, got ${textures.length}`);
      assert.ok(textures[0].frameCount - last >= 5, 'and the ones in between were skipped, not queued');
    } finally {
      client.dispose();
    }
  });

  test('the same goes for the pixels', async () => {
    const client = new syphon.SyphonMetalClient(description);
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
    const client = new syphon.SyphonMetalClient(description);
    let count = 0;
    client.on('texture', (texture) => {
      count++;
      texture.release();
    });
    client.on('data', () => count++);
    await until(() => (count > 2 ? true : undefined));

    client.dispose();
    client.dispose();
    const after = count; // Nothing queued before it may arrive after.
    await sleep(350);

    assert.equal(count, after);
  });

  test('can remove listeners it never had, or already removed', async () => {
    const client = new syphon.SyphonMetalClient(description);
    try {
      const listener = () => {};
      client.off('texture', listener);
      client.off('data', listener);

      client.on('texture', listener);
      client.off('texture', listener);
      client.off('texture', listener);

      let frames = 0;
      client.on('data', () => frames++);
      await until(() => (frames > 0 ? true : undefined));
      client.off('data', () => {});
    } finally {
      client.dispose();
    }
  });

  test('survives being created and disposed while frames arrive', async () => {
    let received = 0;
    for (let i = 0; i < 20; i++) {
      const client = new syphon.SyphonMetalClient(description);
      client.on('texture', (texture) => {
        received++;
        // Some are held for a while, some released at once, some never.
        if (i % 3 === 0) setTimeout(() => texture.release(), 30);
        else if (i % 3 === 1) texture.release();
      });
      client.on('data', () => received++);
      await sleep(40 + (i % 4) * 25);
      client.dispose();
    }
    assert.ok(received > 0);
  });

  test('refuses a description that is not one', () => {
    assert.throws(() => new syphon.SyphonMetalClient({}), TypeError);
    assert.throws(() => new syphon.SyphonMetalClient(), TypeError);
  });
});
