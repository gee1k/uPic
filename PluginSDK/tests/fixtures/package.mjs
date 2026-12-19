// Test-only deterministic STORE ZIP fixture.
import { crc32 } from '../../scripts/update-format.mjs';
export function manifest(overrides = {}) {
  return { id: 'test.plugin', name: 'Test', version: '1.2.3', minHostVersion: '2.1.3',
    publisher: 'Test fixture', description: '', entry: 'plugin.js',
    updateURL: 'https://example.invalid/update.json',
    allowedHosts: ['example.invalid'], endpointFields: [], fields: [], ...overrides };
}
export function packageBytes(manifest, extraEntries = []) {
  const entries = [['manifest.json', Buffer.from(JSON.stringify(manifest))], ['plugin.js', Buffer.from('function prepareUpload(ctx) { return {}; }')], ...extraEntries];
  const pieces = [], central = []; let offset = 0;
  for (const [name, data] of entries) {
    const filename = Buffer.from(name), header = Buffer.alloc(30), directory = Buffer.alloc(46), crc = crc32(data);
    header.writeUInt32LE(0x04034b50); header.writeUInt16LE(20, 4); header.writeUInt16LE(0x800, 6);
    header.writeUInt32LE(crc, 14); header.writeUInt32LE(data.length, 18); header.writeUInt32LE(data.length, 22); header.writeUInt16LE(filename.length, 26);
    directory.writeUInt32LE(0x02014b50); directory.writeUInt16LE(20, 4); directory.writeUInt16LE(20, 6); directory.writeUInt16LE(0x800, 8);
    directory.writeUInt32LE(crc, 16); directory.writeUInt32LE(data.length, 20); directory.writeUInt32LE(data.length, 24);
    directory.writeUInt16LE(filename.length, 28); directory.writeUInt32LE(offset, 42);
    pieces.push(header, filename, data); central.push(directory, filename); offset += 30 + filename.length + data.length;
  }
  const directory = Buffer.concat(central), end = Buffer.alloc(22);
  end.writeUInt32LE(0x06054b50); end.writeUInt16LE(entries.length, 8); end.writeUInt16LE(entries.length, 10);
  end.writeUInt32LE(directory.length, 12); end.writeUInt32LE(offset, 16);
  return Buffer.concat([...pieces, directory, end]);
}
