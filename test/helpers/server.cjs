// A Syphon server in its own process, as a real application would be.
// Publishes a 64x48 picture (a red, green, blue and white square in the four corners, dark grey elsewhere) at 30 fps.
//   node server.cjs <name>
// Prints "ready" once it is published, stops on SIGTERM.
const { SyphonMetalServer } = require('../..');

const WIDTH = 64;
const HEIGHT = 48;
const CORNER = 16;

const COLORS = {
  topLeft: [255, 0, 0],
  topRight: [0, 255, 0],
  bottomLeft: [0, 0, 255],
  bottomRight: [255, 255, 255],
  other: [32, 32, 32],
};

const image = new Uint8ClampedArray(WIDTH * HEIGHT * 4);
for (let y = 0; y < HEIGHT; y++) {
  for (let x = 0; x < WIDTH; x++) {
    const top = y < CORNER;
    const bottom = y >= HEIGHT - CORNER;
    const left = x < CORNER;
    const right = x >= WIDTH - CORNER;
    const [r, g, b] =
      top && left
        ? COLORS.topLeft
        : top && right
          ? COLORS.topRight
          : bottom && left
            ? COLORS.bottomLeft
            : bottom && right
              ? COLORS.bottomRight
              : COLORS.other;
    const i = (y * WIDTH + x) * 4;
    image[i] = r;
    image[i + 1] = g;
    image[i + 2] = b;
    image[i + 3] = 255;
  }
}

const server = new SyphonMetalServer(process.argv[2] || 'node-syphon-test');
const publish = () =>
  server.publishImageData(
    image,
    { x: 0, y: 0, width: WIDTH, height: HEIGHT },
    { width: WIDTH, height: HEIGHT },
    false
  );

publish();
const timer = setInterval(publish, 1000 / 30);
console.log('ready');

process.on('SIGTERM', () => {
  clearInterval(timer);
  server.dispose();
  // Gives the retire notification the time to reach the directory.
  setTimeout(() => process.exit(0), 200);
});
