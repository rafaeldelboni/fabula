// Fabula web hot-reload poller (scripts/web/compile-examples pattern, shared with game
// templates): the bundle shell polls the served game scripts listed in
// FABULA_HOTRELOAD_FILES (each a /path within the served tree, set by
// the build) and mirrors saves into the emscripten virtual FS, where
// the engine's mtime watcher re-evaluates them.
// FABULA_HOTRELOAD_FILES must be defined before this file is appended.
(function () {
  'use strict';
  var polling = false;
  function pollOne(path) {
    return fetch(new URL(path.slice(1), document.baseURI), { cache: 'no-store' })
      .then(function (response) {
        if (!response.ok) return;
        return response.text().then(function (text) {
          var fs = Module.FS;
          if (!fs) return;
          var current;
          try { current = fs.readFile(path, { encoding: 'utf8' }); } catch (e) { return; }
          if (current === text) return;
          fs.writeFile(path, text);
          console.log('fabula: hot reload source changed: ' + path);
        });
      })
      .catch(function () { /* Retry on the next poll. */ });
  }
  setInterval(function () {
    if (polling) return;
    polling = true;
    Promise.all(FABULA_HOTRELOAD_FILES.map(pollOne)).finally(function () { polling = false; });
  }, 1000);
})();
