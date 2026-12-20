addToLibrary({
    $FabulaStorage: {
        prefix: '',
        keyString(ptr, len) {
            const key = new TextDecoder().decode(HEAPU8.subarray(ptr, ptr + len));
            return FabulaStorage.prefix + key;
        },
        decode(value) {
            const binary = atob(value);
            const out = new Uint8Array(binary.length);
            for (let i = 0; i < binary.length; i++) out[i] = binary.charCodeAt(i);
            return out;
        },
        encode(bytes) {
            let binary = '';
            const chunk = 0x8000;
            for (let i = 0; i < bytes.length; i += chunk) {
                binary += String.fromCharCode.apply(null, bytes.subarray(i, i + chunk));
            }
            return btoa(binary);
        },
    },
    fabula_web_storage_init__deps: ['$FabulaStorage'],
    fabula_web_storage_init(ptr, len) {
        FabulaStorage.prefix = new TextDecoder().decode(HEAPU8.subarray(ptr, ptr + len));
    },
    fabula_web_storage_size__deps: ['$FabulaStorage'],
    fabula_web_storage_size(key_ptr, key_len) {
        try {
            const raw = localStorage.getItem(FabulaStorage.keyString(key_ptr, key_len));
            if (raw === null) return -1;
            return FabulaStorage.decode(raw).length;
        } catch (error) {
            return -1;
        }
    },
    fabula_web_storage_read__deps: ['$FabulaStorage'],
    fabula_web_storage_read(key_ptr, key_len, out_ptr, out_len) {
        try {
            const raw = localStorage.getItem(FabulaStorage.keyString(key_ptr, key_len));
            if (raw === null) return -1;
            const bytes = FabulaStorage.decode(raw);
            if (bytes.length > out_len) return -1;
            HEAPU8.set(bytes, out_ptr);
            return bytes.length;
        } catch (error) {
            return -1;
        }
    },
    fabula_web_storage_write__deps: ['$FabulaStorage'],
    fabula_web_storage_write(key_ptr, key_len, data_ptr, data_len) {
        try {
            const bytes = HEAPU8.subarray(data_ptr, data_ptr + data_len);
            localStorage.setItem(FabulaStorage.keyString(key_ptr, key_len), FabulaStorage.encode(bytes));
            return 1;
        } catch (error) {
            return 0;
        }
    },
    fabula_web_storage_delete__deps: ['$FabulaStorage'],
    fabula_web_storage_delete(key_ptr, key_len) {
        try {
            const key = FabulaStorage.keyString(key_ptr, key_len);
            const had = localStorage.getItem(key) !== null;
            if (had) localStorage.removeItem(key);
            return had ? 1 : 0;
        } catch (error) {
            return 0;
        }
    },
});
