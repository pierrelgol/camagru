// Helpers shared by every endpoint test. SITE is defined by the test runner.
const page = new Page();

function check(isTrue, expectation) {
  if (!isTrue) {
    throw new Error('expected: ' + expectation);
  }
}

function includes(text, part) {
  check(text.includes(part), JSON.stringify(part) + ' in ' + JSON.stringify(text.slice(0, 2000)));
}

async function open(path) {
  await page.goto(SITE + path);
}

async function logIn(username, password) {
  await open('/login');
  page.fill('#username', username);
  page.fill('#password', password);
  page.click('.panel button');
  check(await location() === '/studio', username + ' is logged in');
}

async function read(expression) {
  return page.evaluate(expression);
}

async function flash() {
  return read("document.getElementById('flash').textContent.trim()");
}

async function location() {
  return read('location.pathname + location.search');
}

async function count(selector) {
  return Number(await read('document.querySelectorAll(' + JSON.stringify(selector) + ').length'));
}

// Runs in the page, so cookies, CSP and redirects behave as they do for a visitor.
async function request(method, path, fields) {
  return JSON.parse(await page.evaluate(`(async () => {
    const fields = ${JSON.stringify(fields || {})};
    const options = { method: ${JSON.stringify(method)} };

    if (options.method === 'POST') {
      options.body = new URLSearchParams();
      const csrfField = document.querySelector('#actions input[name=csrf_token]');
      if (!('csrf_token' in fields)) options.body.append('csrf_token', csrfField.value);
      for (const name in fields) options.body.append(name, fields[name]);
    }

    const response = await fetch(${JSON.stringify(path)}, options);
    const html = await response.text();
    const flash = new DOMParser().parseFromString(html, 'text/html').getElementById('flash');
    const url = new URL(response.url);
    return {
      status: response.status,
      location: url.pathname + url.search,
      type: response.headers.get('content-type'),
      policy: response.headers.get('content-security-policy'),
      nosniff: response.headers.get('x-content-type-options'),
      flash: flash ? flash.textContent.trim() : '',
      html: html
    };
  })()`));
}

async function get(path) {
  return request('GET', path);
}

async function post(path, fields) {
  return request('POST', path, fields);
}

// Sends stickers as if they were webcam frames: Lightpanda has no camera.
async function capture(fields, frameCount, frameText) {
  return JSON.parse(await page.evaluate(`(async () => {
    const fields = ${JSON.stringify(fields)};
    const body = new FormData();
    if (!('csrf_token' in fields)) body.append('csrf_token', document.querySelector('#actions input').value);
    for (const name in fields) body.append(name, fields[name]);

    let frame = await (await fetch('/public/stickers/crown.png')).blob();
    if (${JSON.stringify(frameText || '')}) frame = new Blob([${JSON.stringify(frameText || '')}], { type: 'image/png' });
    for (let index = 0; index < ${frameCount}; index += 1) body.append('frame', frame, 'frame.png');

    const response = await fetch('/studio', { method: 'POST', body: body });
    const document_ = new DOMParser().parseFromString(await response.text(), 'text/html');
    const photo = document_.querySelector('#strip li a');
    const url = new URL(response.url);
    return {
      status: response.status,
      location: url.pathname + url.search,
      flash: document_.getElementById('flash').textContent.trim(),
      photoCount: document_.querySelectorAll('#strip li').length,
      photoPath: photo ? photo.getAttribute('href') : ''
    };
  })()`));
}

async function firstBytes(path) {
  return JSON.parse(await page.evaluate(`(async () => {
    const response = await fetch(${JSON.stringify(path)});
    const bytes = new Uint8Array(await response.arrayBuffer());
    return { type: response.headers.get('content-type'), start: Array.from(bytes.slice(0, 6)), length: bytes.length };
  })()`));
}

// Lightpanda has no camera and cannot draw, so only those two are faked; app.js and the server are the real ones.
// The address opened first has no app.js of its own, so the script starts once, after the fakes are in place.
async function openStudioWithCamera() {
  await open('/photo/0/image');
  check(await page.evaluate(`(async () => {
    const studio = new DOMParser().parseFromString(await (await fetch('/studio')).text(), 'text/html');
    document.body.innerHTML = studio.body.innerHTML;

    window.problems = [];
    window.addEventListener('error', event => window.problems.push(event.message));
    window.confirm = () => true;
    navigator.mediaDevices = { getUserMedia: () => Promise.resolve({}) };
    Object.getPrototypeOf(document.createElement('canvas').getContext('2d')).drawImage = () => {};
    await useAsFrame('/public/stickers/crown.png');

    async function useAsFrame(path) {
      const bytes = new Uint8Array(await (await fetch(path)).arrayBuffer());
      const dataUrl = 'data:image/jpeg;base64,' + btoa(Array.from(bytes, byte => String.fromCharCode(byte)).join(''));
      HTMLCanvasElement.prototype.toDataURL = () => dataUrl;
    }
    window.useAsFrame = useAsFrame;

    const script = document.createElement('script');
    script.src = '/public/app.js';
    const started = new Promise(resolve => { script.onload = resolve; });
    document.body.appendChild(script);
    await started;
    document.getElementById('webcam').dispatchEvent(new Event('loadeddata'));
    return 'ready';
  })()`) === 'ready', 'the studio with a camera');
}
