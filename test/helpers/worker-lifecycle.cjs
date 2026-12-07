// A process whose main thread never loads node-syphon: only a worker does, and the main thread ends it while frames arrive.
// This is the case where Node unloads the addon along with the worker.
//
//   node worker-lifecycle.cjs client <terminate|exit> <server description, JSON>
//     the worker holds a client on a server that runs already;
//   node worker-lifecycle.cjs directory-and-client <terminate|exit>
//     the worker also holds the directory, so this script starts the server once the directory listens.
const { Worker, isMainThread, parentPort, workerData } = require('node:worker_threads');

const NAME = `node-syphon-test-lifecycle-${process.pid}`;

if (isMainThread) {
  const { spawn } = require('node:child_process');
  const [mode, ending, description] = process.argv.slice(2);
  let server;

  const worker = new Worker(__filename, { workerData: { mode, ending, name: NAME, description } });

  worker.on('error', (error) => {
    console.error(error);
    server?.kill('SIGTERM');
    process.exit(1);
  });
  worker.on('message', (message) => {
    if (message === 'listening') {
      server = spawn(process.execPath, [require('node:path').join(__dirname, 'server.cjs'), NAME], { stdio: 'ignore' });
    } else if (message === 'receiving' && ending === 'terminate') {
      worker.terminate();
    }
  });
  worker.on('exit', () => {
    server?.kill('SIGTERM');
    console.log('done');
    process.exit(0);
  });
} else {
  const { SyphonServerDirectory, SyphonMetalClient } = require('../..');
  const { mode, ending, name, description } = workerData;

  const receive = (server) => {
    const client = new SyphonMetalClient(server);
    let received = 0;
    client.on('texture', (texture) => {
      texture.release();
      if (++received === 3) {
        parentPort.postMessage('receiving');
        if (ending === 'exit') {
          client.dispose();
          process.exit(0);
        }
      }
    });
  };

  if (mode === 'client') {
    receive(JSON.parse(description));
  } else {
    const directory = new SyphonServerDirectory();
    directory.on('announce', (server) => {
      if (server.SyphonServerDescriptionNameKey === name) receive(server);
    });
    directory.listen();
    setTimeout(() => parentPort.postMessage('listening'), 500);
  }
}
