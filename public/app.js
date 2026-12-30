'use strict';

// Written for Firefox 41 and Chrome 46: no let, no async, no srcObject or mediaDevices taken for granted.
(function () {
  var FRAME_COUNT = 8;
  var FRAME_INTERVAL_MS = 200;
  var SCROLL_MARGIN_PX = 600;
  var DOUBLE_CLICK_MS = 1000;
  var postCount = 0;
  var latestPosts = {};

  function byId(id) {
    return document.getElementById(id);
  }

  function fetchPage(url, options) {
    options.credentials = 'same-origin';
    return fetch(url, options).then(function (response) {
      return response.text().then(function (html) {
        var fresh = new DOMParser().parseFromString(html, 'text/html');

        return { url: response.url, status: response.status, document: fresh };
      });
    });
  }

  function showError(message) {
    var paragraph = document.createElement('p');
    paragraph.className = 'flash flash-error';
    paragraph.textContent = message;
    byId('flash').textContent = '';
    byId('flash').appendChild(paragraph);
  }

  // Every form also works as a plain page load; this posts it and swaps only the parts that changed.
  function postAndSwap(url, formData, selectorList, button) {
    var selectors = selectorList.split(' ');
    var focused = document.activeElement;

    postCount += 1;
    var postNumber = postCount;
    selectors.forEach(function (selector) { latestPosts[selector] = postNumber; });

    button.disabled = true;

    return fetchPage(url, { method: 'POST', body: formData }).then(function (page) {
      // The session ended or the photo is gone: this page is out of date.
      if (page.status === 403 || page.status === 404) {
        location.reload();
        return;
      }

      var swaps = selectors.filter(function (selector) {
        // A slow reply must not undo what a later one already shows.
        return latestPosts[selector] === postNumber;
      }).map(function (selector) {
        return { current: document.querySelector(selector), fresh: page.document.querySelector(selector) };
      });

      if (swaps.some(function (swap) { return !swap.fresh; })) {
        location.href = page.url;
        return;
      }

      byId('flash').textContent = '';
      swaps.forEach(function (swap) {
        var hadFocus = swap.current.contains(focused);
        var fresh = document.importNode(swap.fresh, true);

        swap.current.parentNode.replaceChild(fresh, swap.current);

        if (hadFocus && fresh.querySelector('textarea, button')) {
          fresh.querySelector('textarea, button').focus();
        }
      });
    }).catch(function () {
      showError('Camagru cannot be reached. Check your connection and try again.');
    }).then(function () {
      button.disabled = false;
    });
  }

  document.addEventListener('click', function (event) {
    var button = event.target.closest('button[formaction]');

    if (!button) {
      return;
    }

    if (button.hasAttribute('data-confirm') && !confirm(button.getAttribute('data-confirm'))) {
      event.preventDefault();
      return;
    }

    if (button.hasAttribute('data-swap')) {
      event.preventDefault();
      postAndSwap(button.getAttribute('formaction'), new FormData(byId('actions')), button.getAttribute('data-swap'), button);
    }
  });

  document.addEventListener('submit', function (event) {
    var form = event.target;

    if (form.id === 'studio-form') {
      return;
    }

    if (form.hasAttribute('data-swap')) {
      event.preventDefault();
      postAndSwap(form.action, new FormData(form), form.getAttribute('data-swap'), form.querySelector('button'));
      return;
    }

    // Signing up twice by double-clicking would report the new username as taken.
    if (Date.now() - (form.submittedAt || 0) < DOUBLE_CLICK_MS) {
      event.preventDefault();
      return;
    }

    form.submittedAt = Date.now();
  });

  function startInfiniteGallery() {
    var isLoading = false;

    function loadOlder() {
      var older = byId('older');

      if (isLoading || !older || older.getBoundingClientRect().top > window.innerHeight + SCROLL_MARGIN_PX) {
        return;
      }

      isLoading = true;
      fetchPage(older.href, {}).then(function (page) {
        var pager = byId('pager');

        Array.prototype.forEach.call(page.document.querySelectorAll('.card'), function (card) {
          byId('gallery').appendChild(document.importNode(card, true));
        });
        pager.parentNode.replaceChild(document.importNode(page.document.getElementById('pager'), true), pager);
        isLoading = false;
        loadOlder();
      }).catch(function () {
        // The "Older photos" link stays on the page and still works.
        isLoading = false;
      });
    }

    window.addEventListener('scroll', loadOlder);
    window.addEventListener('resize', loadOlder);
    loadOlder();
  }

  function openWebcam() {
    if (navigator.mediaDevices && navigator.mediaDevices.getUserMedia) {
      return navigator.mediaDevices.getUserMedia({ video: true });
    }

    return new Promise(function (resolve, reject) {
      var legacyGetUserMedia = navigator.webkitGetUserMedia || navigator.mozGetUserMedia;

      if (!legacyGetUserMedia) {
        reject(new Error('no webcam support'));
        return;
      }

      legacyGetUserMedia.call(navigator, { video: true }, resolve, reject);
    });
  }

  function startStudio(form) {
    var stage = byId('stage');
    var webcam = byId('webcam');
    var still = byId('still');
    var overlay = byId('overlay');
    var stageMessage = byId('stage-message');
    var upload = byId('upload');
    var useWebcam = byId('use-webcam');
    var takePhoto = byId('take-photo');
    var takeGif = byId('take-gif');
    var isWebcamReady = false;
    var isStillReady = false;
    var isBusy = false;
    var isDragging = false;
    var grip = { x: 0, y: 0 };

    function refresh() {
      var sticker = form.querySelector('input[name=sticker]:checked');
      var isReady = Boolean(sticker) && !isBusy;

      takePhoto.disabled = !(isReady && (isWebcamReady || isStillReady));
      upload.disabled = isBusy;
      useWebcam.disabled = isBusy;
      takeGif.disabled = !(isReady && isWebcamReady && !isStillReady);
      still.hidden = !isStillReady;
      webcam.hidden = isStillReady;
      useWebcam.hidden = !(isStillReady && isWebcamReady);
      stageMessage.hidden = isWebcamReady || isStillReady;
      overlay.hidden = !sticker;

      if (sticker) {
        overlay.src = '/public/stickers/' + sticker.value + '.png';
        overlay.style.left = form.elements.x.value + '%';
        overlay.style.top = form.elements.y.value + '%';
        overlay.style.width = form.elements.scale.value + '%';
      }
    }

    function percentagesAt(point) {
      var box = stage.getBoundingClientRect();

      return {
        x: (point.clientX - box.left) / box.width * 100,
        y: (point.clientY - box.top) / box.height * 100
      };
    }

    // Keeps the sticker under the spot where it was grabbed, instead of centring it on the pointer.
    function grab(point) {
      var start = percentagesAt(point);

      grip.x = form.elements.x.value - start.x;
      grip.y = form.elements.y.value - start.y;
    }

    function dragTo(point) {
      var target = percentagesAt(point);

      form.elements.x.value = target.x + grip.x;
      form.elements.y.value = target.y + grip.y;
      refresh();
    }

    function captureFrame(width, height) {
      var source = webcam;
      var sourceWidth = webcam.videoWidth;
      var sourceHeight = webcam.videoHeight;

      if (isStillReady) {
        source = still;
        sourceWidth = still.naturalWidth;
        sourceHeight = still.naturalHeight;
      }

      var zoom = Math.max(width / sourceWidth, height / sourceHeight);
      var canvas = document.createElement('canvas');
      var context = canvas.getContext('2d');

      canvas.width = width;
      canvas.height = height;
      context.fillStyle = '#fff';
      context.fillRect(0, 0, width, height);
      context.drawImage(
        source,
        (width - sourceWidth * zoom) / 2,
        (height - sourceHeight * zoom) / 2,
        sourceWidth * zoom,
        sourceHeight * zoom
      );

      return dataUrlToBlob(canvas.toDataURL('image/jpeg', 0.92));
    }

    // canvas.toBlob only exists since Chrome 50.
    function dataUrlToBlob(dataUrl) {
      var binary = atob(dataUrl.split(',')[1]);
      var bytes = new Uint8Array(binary.length);

      for (var index = 0; index < binary.length; index += 1) {
        bytes[index] = binary.charCodeAt(index);
      }

      return new Blob([bytes], { type: 'image/jpeg' });
    }

    function finishCapture() {
      isBusy = false;
      refresh();
    }

    function capture(frames, frameCount, width, height) {
      isBusy = true;
      refresh();

      try {
        frames.push(captureFrame(width, height));
      } catch (error) {
        // Some images, such as certain SVG files, can be shown but not read back.
        takeGif.textContent = 'Record GIF';
        showError('Your browser cannot use that image. Try another one.');
        finishCapture();
        return;
      }

      if (frames.length < frameCount) {
        setTimeout(function () { capture(frames, frameCount, width, height); }, FRAME_INTERVAL_MS);
        return;
      }

      var formData = new FormData(form);

      frames.forEach(function (frame) {
        formData.append('frame', frame, 'frame.jpg');
      });

      takeGif.textContent = 'Record GIF';
      postAndSwap(form.action, formData, form.getAttribute('data-swap'), takePhoto).then(finishCapture);
    }

    form.addEventListener('submit', function (event) {
      event.preventDefault();

      if (!takePhoto.disabled) {
        capture([], 1, 800, 600);
      }
    });

    takeGif.addEventListener('click', function () {
      takeGif.textContent = 'Recording…';
      capture([], FRAME_COUNT, 400, 300);
    });

    form.addEventListener('change', function (event) {
      if (event.target.name === 'sticker') {
        form.elements.scale.value = event.target.getAttribute('data-scale');

        if (event.target.value === 'frame') {
          form.elements.x.value = 50;
          form.elements.y.value = 50;
        }
      }

      refresh();
    });

    form.addEventListener('input', refresh);

    upload.addEventListener('change', function () {
      if (upload.files.length === 0) {
        return;
      }

      still.src = URL.createObjectURL(upload.files[0]);
    });

    still.addEventListener('load', function () {
      if (upload.files.length === 0) {
        return;
      }

      byId('flash').textContent = '';
      isStillReady = true;
      refresh();
    });

    still.addEventListener('error', function () {
      isStillReady = false;
      upload.value = '';
      showError('That file is not an image your browser can read.');
      refresh();
    });

    useWebcam.addEventListener('click', function () {
      isStillReady = false;
      upload.value = '';
      refresh();
    });

    overlay.addEventListener('mousedown', function (event) {
      event.preventDefault();
      grab(event);
      isDragging = true;
    });
    document.addEventListener('mouseup', function () {
      isDragging = false;
    });
    document.addEventListener('mousemove', function (event) {
      if (isDragging) {
        dragTo(event);
      }
    });
    overlay.addEventListener('touchstart', function (event) {
      grab(event.touches[0]);
    });
    overlay.addEventListener('touchmove', function (event) {
      event.preventDefault();
      dragTo(event.touches[0]);
    });

    webcam.addEventListener('loadeddata', function () {
      isWebcamReady = true;
      refresh();
    });

    openWebcam().then(function (stream) {
      if ('srcObject' in webcam) {
        webcam.srcObject = stream;
      } else {
        webcam.src = URL.createObjectURL(stream);
      }
    }).catch(function () {
      stageMessage.textContent = 'No webcam available. Choose an image below instead.';
    });

    refresh();
  }

  if (byId('gallery')) {
    startInfiniteGallery();
  }

  if (byId('studio-form')) {
    startStudio(byId('studio-form'));
  }
}());
