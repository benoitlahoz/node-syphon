# node-syphon

Superficial bindings between [`Syphon-Framework`](https://github.com/Syphon/Syphon-Framework) and `node.js`, that supports both Intel and Silicon architectures.

`node-syphon` provides Javascript functions to handle publishing and subcribing to Syphon textures in OpenGL and Metal as:

- Pixel buffers/arrays (`Uint8Array`).
- IOSurface handles (Metal client `texture` channel, zero copy). Used with Electron's [`sharedTexture`](https://www.electronjs.org/docs/latest/api/shared-texture) module to get a `VideoFrame` in a renderer: tried with Electron 44.

## Donate / Sponsor

If you find this package useful, contribute to the author's open source work by donating here! Thank you!

[![paypal](https://img.shields.io/badge/contribute-Paypal-2ea44f)](https://www.paypal.com/donate/?hosted_button_id=C2ABZ3KBUXF92)

## Table of Contents

- [node-syphon](#node-syphon)
  - [Donate / Sponsor](#donate--sponsor)
  - [Table of Contents](#table-of-contents)
  - [Install](#install)
  - [Examples](#examples)
  - [Usage](#usage)
    - [Client](#client)
    - [Texture handles (Metal client)](#texture-handles-metal-client)
    - [What to know about clients](#what-to-know-about-clients)
    - [Server](#server)
        - [OpenGL](#opengl)
        - [Metal](#metal)
  - [Contribute](#contribute)
  - [Tests](#tests)
  - [Performances](#performances)
  - [TODO](#todo)
  - [Used In](#used-in)

## Install

```sh
yarn add node-syphon
```

## Examples

- [Command line examples](https://github.com/benoitlahoz/node-syphon-cli-examples)
- [Electron pixel data & shared texture handle](https://github.com/benoitlahoz/node-syphon-electron-example)

## Usage

### Client

```typescript
import {
  SyphonOpenGLClient,
  SyphonServerDirectory,
  SyphonServerDirectoryListenerChannel,
} from 'node-syphon';

const directory = new SyphonServerDirectory();

directory.on(
  SyphonServerDirectoryListenerChannel.SyphonServerAnnounceNotification,
  (server: any) => {
    console.log('Server announce', server);

    if (directory.servers.length > 0 && !client) {
      console.log('Create');

      client = new SyphonOpenGLClient(directory.servers[directory.servers.length - 1]);

      client.on('data', (frame: SyphonFrameData) => {
        console.log('Frame received', frame);

        const buffer: Buffer = frame.buffer; // RGBA.
        const width: number = frame.width;
        const height: number = frame.height;

        // ...
      });
    }
  }
);

directory.on(SyphonServerDirectoryListenerChannel.SyphonServerRetireNotification, (server: any) => {
  console.log('Server retire', server);
  console.log(directory.servers);
});

directory.listen();
```

`on('frame')` still works but is deprecated: use `on('data')`.

### Texture handles (Metal client)

`SyphonMetalClient` can give the `IOSurface` of each frame instead of its pixels, so that nothing is copied by the CPU:

```typescript
import { SyphonMetalClient } from 'node-syphon';

const client = new SyphonMetalClient(server);

client.on('texture', (texture) => {
  texture.surface; // Buffer: the IOSurfaceRef (a pointer, 8 bytes).
  texture.width;
  texture.height;
  texture.pixelFormat; // 'bgra'
  texture.frameCount; // Increases with every frame.

  // ...

  // When you are done with it. It is safe to call it twice.
  texture.release();
});
```

In Electron (tried with 44), the main process can import the surface and send it to a renderer as a `VideoFrame`, that WebGL and WebGPU can use as any image source:

```typescript
import { sharedTexture } from 'electron';

client.on('texture', async (texture) => {
  const imported = sharedTexture.importSharedTexture({
    textureInfo: {
      pixelFormat: 'bgra',
      codedSize: { width: texture.width, height: texture.height },
      handle: { ioSurface: texture.surface },
    },
  });

  try {
    await sharedTexture.sendSharedTexture({ frame: window.webContents.mainFrame, importedSharedTexture: imported });
  } finally {
    imported.release();
    texture.release();
  }
});
```

`sharedTexture` is an experimental API of Electron.

#### Reading the handle in the renderer

The preload registers the receiver (before the main process sends anything: `sendSharedTexture` times out after one second), and the renderer turns each imported texture into a `VideoFrame`:

```typescript
// preload.ts
import { sharedTexture } from 'electron';
import { contextBridge } from 'electron/renderer';

contextBridge.exposeInMainWorld('textures', {
  onSharedTexture: (callback: (imported: Electron.SharedTextureImported) => void) =>
    sharedTexture.setSharedTextureReceiver(async ({ importedSharedTexture }) => {
      try {
        callback(importedSharedTexture);
      } finally {
        importedSharedTexture.release();
      }
    }),
});
```

**WebGL** takes the `VideoFrame` like any other image source. Close the frames you are done with:

```typescript
const gl = canvas.getContext('webgl2')!;
const texture = gl.createTexture();

let current: VideoFrame | null = null;

window.textures.onSharedTexture((imported) => {
  current?.close();
  current = imported.getVideoFrame();
});

const draw = () => {
  if (current) {
    gl.bindTexture(gl.TEXTURE_2D, texture);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.LINEAR);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_S, gl.CLAMP_TO_EDGE);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_WRAP_T, gl.CLAMP_TO_EDGE);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA, gl.RGBA, gl.UNSIGNED_BYTE, current);
  }
  // ... draw with `texture`.
  requestAnimationFrame(draw);
};
requestAnimationFrame(draw);
```

**WebGPU** imports it as an external texture, sampled with `texture_external` in WGSL (as in the reference repository below). An external texture is only valid for the frame it was imported in: import it again at each frame, and close the `VideoFrame` once the commands that use it are submitted.

```typescript
window.textures.onSharedTexture((imported) => {
  const frame = imported.getVideoFrame();
  const texture = device.importExternalTexture({ source: frame });

  // ... create a bind group with `texture`, encode and submit the commands.

  frame.close();
});
```

```wgsl
@group(0) @binding(1) var videoTexture: texture_external;
// ... textureSampleBaseClampToEdge(videoTexture, mySampler, uv)
```

What was tried here: the WebGL path (a Syphon server to a `sampler2D`, Electron 44, `contextIsolation` disabled in the test window). The preload above uses `contextBridge` as Electron's own example does, and the WebGPU path follows the reference: neither was run for this README.

[reitowo/electron-test-import-texture](https://github.com/reitowo/electron-test-import-texture) has complete WebGL and WebGPU renderers, by the author of Electron's `sharedTexture` (it was written against an earlier name of the receiver, `receiveFromMain`: today it is `setSharedTextureReceiver`).

### What to know about clients

- **Only the latest frame is kept.** When your callback is slower than the server, the frames in between are dropped (their textures released) instead of piling up. This is true of `texture` and `data`, Metal and OpenGL.
- **Keep the callbacks short.** They run on the JavaScript thread, and if one takes longer than a frame, the next is ready before it ends: the event loop (timers, I/O) then never gets its turn. Hand the work to something else.
- **Release the textures.** Each `texture` keeps its `IOSurface` alive until `release()`. Releasing is idempotent, and `dispose()` releases whatever is left.
- **A surface belongs to the process that received it.** It is not a global surface: give it to another process through the means that process offers (for Electron, `sharedTexture`), not as a number.
- **A new `IOSurface` is created for every frame.** Frames are not pooled: reusing a surface that a consumer may still read would tear the image, and there is no way to know when it is done.
- **`dispose()` can be called any number of times**, at any moment, even while frames arrive. Once it returned, no callback is called anymore: what was queued for the event loop is dropped.
- **Workers are supported.** A client can live in a `worker_thread`. The addon stays loaded for the life of the process, so a worker that ends (`terminate()`, `process.exit()`) leaves nothing behind that would call code that is gone. Electron documents `sharedTexture` for the main and renderer processes only: if you receive in a worker, send the `surface` and `frameCount` to the main thread, and call `release()` in the worker once it is done.
- **The directory runs in its own process.** It leaves with its parent, even a killed one, and `SyphonServerDirectory` does not keep your process alive once it is disposed.
- **Do not count on servers that were already running being announced.** The directory announces the servers it sees appear: start listening before they start, or keep the description you got.
- macOS only.

### Server

##### OpenGL

```typescript
import { SyphonOpenGLServer } from 'node-syphon';

// Create a server.
const server = new SyphonOpenGLServer('My awesome server');

const size = 50 * 50 * 4;
const clamp = 255;

let data: any = new Uint8ClampedArray(size);

// Generate random pixels.
for (let i = 0; i < size; i = i + 4) {
  data[i] = Math.floor(Math.random() * Math.min(255, clamp));
  data[i + 1] = Math.floor(Math.random() * Math.min(255, clamp));
  data[i + 2] = Math.floor(Math.random() * Math.min(255, clamp));
  data[i + 3] = 255;
}

// Send frames.
const interval = setInterval(() => {
  server.publishImageData(
    data,

    // Region.

    { x: 0, y: 0, width: 50, height: 50 },

    // Texture dimensions.

    { width: 50, height: 50 },

    // Flipped.

    false,

    // Texture target (defaults to 'GL_RECTANGLE_EXT').

    'GL_TEXTURE_2D'
  );
}, 1000 / 60);
```

##### Metal

```typescript
import { SyphonMetalServer } from 'node-syphon';

// Create a server.
const server = new SyphonMetalServer('My awesome server');

const size = 50 * 50 * 4;
const clamp = 255;

let data: any = new Uint8ClampedArray(size);

// Generate random pixels.
for (let i = 0; i < size; i = i + 4) {
  data[i] = Math.floor(Math.random() * Math.min(255, clamp));
  data[i + 1] = Math.floor(Math.random() * Math.min(255, clamp));
  data[i + 2] = Math.floor(Math.random() * Math.min(255, clamp));
  data[i + 3] = 255;
}

// Send frames.
const interval = setInterval(() => {
  server.publishImageData(
    data,

    // Region.

    { x: 0, y: 0, width: 50, height: 50 },

    // Texture dimensions.

    { width: 50, height: 50 },

    // Flipped.

    false
  );
}, 1000 / 60);
```

## Contribute

See [CONTRIBUTING.md](./CONTRIBUTING.md)

## Tests

macOS only, with the addon built (`yarn build`):

```sh
yarn test
```

They start Syphon servers of their own (in other processes) and cover the clients, the directory, and workers that end while receiving. Node 22 or later.

## Performances

As of v0.6.1, the `electron` **client** example getting a **1920x1080** image from VDMX has a latency of **8 milliseconds** on a MacPro 2013.

## TODO

- [ ] Test the server description NSImage->Napi::Buffer.
- [ ] Experiment WebGPU Native to and from Browser.

## Used In

- [ISF Studio](https://isf-studio.app): a studio to write, compose and export ISF shaders.
