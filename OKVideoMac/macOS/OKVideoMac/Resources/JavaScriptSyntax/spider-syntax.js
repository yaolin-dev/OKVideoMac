// Provider source is input data; the inspector never evaluates it.
(function(root, factory) {
    if (typeof module === 'object' && module.exports) module.exports = factory(require('./okvideo-acorn.js'));
    else root.OKVideoSyntax = factory(root.acorn);
})(typeof globalThis === 'object' ? globalThis : this, function(acorn) {
'use strict';
const MAX_SOURCE_BYTES = 5 * 1024 * 1024;
const CATVOD_MODULES = new Set([
    'catvod', 'catvod:host', 'assets://js/lib/catvod.js',
    'assets://js/lib/net.js', 'assets://js/lib/dialog.js',
    'assets://js/lib/spider.js'
]);

function utf8Length(value) {
    let bytes = 0;
    for (const character of value) {
        const point = character.codePointAt(0);
        bytes += point < 0x80 ? 1 : point < 0x800 ? 2 : point < 0x10000 ? 3 : 4;
        if (bytes > MAX_SOURCE_BYTES) return bytes;
    }
    return bytes;
}

function constantString(node, depth = 0) {
    if (!node || depth > 16) return null;
    if (node.type === 'Literal') return typeof node.value === 'string' ? node.value : null;
    if (node.type === 'BinaryExpression' && node.operator === '+') {
        const left = constantString(node.left, depth + 1), right = constantString(node.right, depth + 1);
        return left !== null && right !== null && left.length + right.length <= 16384 ? left + right : null;
    }
    if (node.type === 'TemplateLiteral') {
        let value = node.quasis[0].value.cooked;
        if (value === null) return null;
        for (let i = 0; i < node.expressions.length; i++) {
            const part = constantString(node.expressions[i], depth + 1), suffix = node.quasis[i + 1].value.cooked;
            if (part === null || suffix === null || value.length + part.length + suffix.length > 16384) return null;
            value += part + suffix;
        }
        return value;
    }
    return null;
}

function inspect(source) {
    if (typeof source !== 'string' || utf8Length(source) > MAX_SOURCE_BYTES) {
        throw new Error('JavaScript source exceeds the supported size');
    }
    let ast, sourceType = 'module';
    try {
        ast = acorn.parse(source, { ecmaVersion: 'latest', sourceType, allowHashBang: true });
    } catch (moduleError) {
        // Older global scripts may use sloppy-mode syntax. This is a second
        // syntax parse, never a second execution or a runtime fallback.
        sourceType = 'script';
        try { ast = acorn.parse(source, { ecmaVersion: 'latest', sourceType, allowHashBang: true }); }
        catch (_) {
            const error = new Error('JavaScript syntax could not be parsed');
            error.line = moduleError.loc?.line;
            error.column = moduleError.loc?.column;
            throw error;
        }
    }
    const imports = new Set();
    const staticImports = new Set(), dynamicImports = new Set();
    let computedImports = false, usesCatVod = false, visited = 0;
    const pending = [ast];
    while (pending.length) {
        const node = pending.pop();
        if (!node || typeof node !== 'object') continue;
        if (++visited > 500000) throw new Error('JavaScript syntax tree exceeds the supported size');
        if (['ImportDeclaration', 'ImportExpression', 'ExportAllDeclaration', 'ExportNamedDeclaration'].includes(node.type) && node.source) {
            const name = constantString(node.source);
            if (name === null) computedImports = true;
            else {
                imports.add(name);
                (node.type === 'ImportExpression' ? dynamicImports : staticImports).add(name);
                if (CATVOD_MODULES.has(name)) usesCatVod = true;
            }
        }
        for (const value of Object.values(node)) {
            if (Array.isArray(value)) {
                for (let i = value.length - 1; i >= 0; i--) if (value[i] && typeof value[i] === 'object') pending.push(value[i]);
            } else if (value && typeof value === 'object') pending.push(value);
        }
    }
    const declaration = ast.body.find(node => node.type === 'ExportDefaultDeclaration')?.declaration;
    return { schema: 1, sourceType, imports: [...imports], staticImports: [...staticImports], dynamicImports: [...dynamicImports], usesCatVod, computedImports,
        defaultExportKind: declaration?.type ?? null };
}

return { inspect };
});
