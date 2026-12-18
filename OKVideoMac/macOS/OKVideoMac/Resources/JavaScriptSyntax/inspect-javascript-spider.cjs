'use strict';
const { inspect } = require('./spider-syntax.js');
const MAX_SOURCE_BYTES = 5 * 1024 * 1024;
module.exports = { inspect };

if (require.main === module) {
    let total = 0;
    const chunks = [];
    function fail(error) {
        process.stderr.write(JSON.stringify({ error: error.message, line: error.line, column: error.column }) + '\n');
        process.exitCode = 2;
    }
    process.stdin.on('data', chunk => {
        total += chunk.length;
        if (total > MAX_SOURCE_BYTES) {
            process.stdin.destroy();
            fail(new Error('JavaScript source exceeds the supported size'));
        } else chunks.push(chunk);
    });
    process.stdin.on('error', fail);
    process.stdin.on('end', () => {
        if (process.exitCode) return;
        try { process.stdout.write(JSON.stringify(inspect(Buffer.concat(chunks).toString('utf8'))) + '\n'); }
        catch (error) { fail(error); }
    });
}
