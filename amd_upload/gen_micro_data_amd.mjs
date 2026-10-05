// Generates the sorted u32 arrays that the micro-benchmark and the fusion benchmark read.
// Same distribution as scripts/create_data.cpp, which produced the data on the other platforms:
// every array holds N values drawn uniformly from [1, range], sorted, duplicates kept.
// File format: 8-byte little-endian length, then N 32-bit values.
//
// Usage: node amd_upload/gen_micro_data_amd.mjs [ranges] [sizes]
//   ranges  "e6" (micro-benchmark, default) or "e2 e6" (fusion needs e2 as well)
//   sizes   sizes in millions, space separated (default: 1 2 4 8 16 32 64 128)
// Disk: one range of the default sizes is about 2 GB, both ranges about 4 GB.
import { createWriteStream, existsSync, mkdirSync, statSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const ROOT = join(dirname(fileURLToPath(import.meta.url)), '..');
const OUT_DIR = join(ROOT, 'public', 'data');
const ranges = (process.argv[2] ?? 'e6').split(/\s+/).filter(Boolean);
const sizes = (process.argv[3] ?? '1 2 4 8 16 32 64 128').split(/\s+/).filter(Boolean).map(Number);

mkdirSync(OUT_DIR, { recursive: true });

function sortedRandom(n, range) {
    const v = new Uint32Array(n);
    for (let i = 0; i < n; i++) v[i] = 1 + Math.floor(Math.random() * range);
    v.sort();
    return v;
}

function write(file, v) {
    return new Promise((resolve, reject) => {
        const header = Buffer.alloc(8);
        header.writeBigUInt64LE(BigInt(v.length));
        const out = createWriteStream(file);
        out.on('error', reject);
        out.on('close', resolve);
        out.write(header);
        out.end(Buffer.from(v.buffer, v.byteOffset, v.byteLength));
    });
}

const ok = (f) => existsSync(f) && statSync(f).size > 8;

for (const range of ranges) {
    const limit = 10 ** Number(range.slice(1));
    for (const size of sizes) {
        const n = size * 1_000_000;
        const a = join(OUT_DIR, `A_${size}${range}.bin`);
        const b = join(OUT_DIR, `B_${size}${range}.bin`);
        if (ok(a) && ok(b)) {
            console.log(`skip ${size}M ${range} (already present)`);
            continue;
        }
        const t0 = Date.now();
        await write(a, sortedRandom(n, limit));
        await write(b, sortedRandom(n, limit));
        console.log(`${size}M ${range} (values 1..${limit}) in ${((Date.now() - t0) / 1000).toFixed(1)}s`);
    }
}
console.log(`done, files are in ${OUT_DIR}`);
