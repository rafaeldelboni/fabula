(function () {
  'use strict';

  const canvas = document.getElementById('canvas');
  const style = document.createElement('style');
  style.textContent = `
    #canvas {
      display: block;
      position: fixed;
      inset: 0;
      margin: auto;
      width: min(100vw, calc(100vh * var(--game-aspect)));
      width: min(100vw, calc(100dvh * var(--game-aspect)));
      height: auto;
    }
  `;
  document.head.append(style);

  function updateAspect() {
    if (canvas.width && canvas.height) {
      canvas.style.setProperty('--game-aspect', canvas.width / canvas.height);
    }
  }

  updateAspect();
  new MutationObserver(updateAspect).observe(canvas, {
    attributes: true,
    attributeFilter: ['width', 'height']
  });
})();
