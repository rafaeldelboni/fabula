addToLibrary({
    $FabulaPointer: {
        enabled: false,
        x: 0,
        y: 0,
        reset() {
            FabulaPointer.x = 0;
            FabulaPointer.y = 0;
        },
        click() {
            const canvas = Module.canvas;
            if (document.pointerLockElement === canvas || !canvas.requestPointerLock) return;
            canvas.focus();
            canvas.requestPointerLock()?.then(() => {
                if (!FabulaPointer.enabled && document.pointerLockElement === canvas) document.exitPointerLock();
            }, () => {});
        },
        move(event) {
            if (document.pointerLockElement !== Module.canvas) return;
            FabulaPointer.x += event.movementX;
            FabulaPointer.y += event.movementY;
        },
    },
    fabula_web_set_pointer_capture__deps: ['$FabulaPointer'],
    fabula_web_set_pointer_capture(enabled) {
        const canvas = Module.canvas;
        FabulaPointer.enabled = enabled;
        if (enabled) {
            canvas.addEventListener('click', FabulaPointer.click);
            document.addEventListener('mousemove', FabulaPointer.move);
            document.addEventListener('pointerlockchange', FabulaPointer.reset);
        } else {
            canvas.removeEventListener('click', FabulaPointer.click);
            document.removeEventListener('mousemove', FabulaPointer.move);
            document.removeEventListener('pointerlockchange', FabulaPointer.reset);
            if (document.pointerLockElement === canvas) document.exitPointerLock();
        }
        FabulaPointer.reset();
    },
    fabula_web_read_pointer_motion__deps: ['$FabulaPointer'],
    fabula_web_read_pointer_motion(delta) {
        if (document.pointerLockElement !== Module.canvas) return 0;
        HEAPF32[delta >> 2] = FabulaPointer.x;
        HEAPF32[(delta >> 2) + 1] = FabulaPointer.y;
        FabulaPointer.reset();
        return 1;
    },
});
