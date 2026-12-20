(function () {
  'use strict';

  // Browsers keep an AudioContext suspended until a user gesture.
  // miniaudio already listens for click/touchend; pointerdown and keydown
  // also unlock it so keyboard-only play works on the web.
  const events = ['pointerdown', 'keydown', 'touchstart'];

  function unlock() {
    if (typeof window.miniaudio === 'undefined' ||
        typeof window.miniaudio.unlock !== 'function') return;
    window.miniaudio.unlock();
    for (const name of events) window.removeEventListener(name, unlock, true);
  }

  for (const name of events) window.addEventListener(name, unlock, true);
})();
