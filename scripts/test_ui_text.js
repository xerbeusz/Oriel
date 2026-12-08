// Optional JS adapter regression test: node scripts/test_ui_text.js
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const qml = path.join(__dirname, '../qml');
const source = fs
    .readFileSync(path.join(qml, 'UiText.js'), 'utf8')
    .replace(/^\.pragma library\s*/, '');
const en = JSON.parse(fs.readFileSync(path.join(qml, 'i18n/en.json'), 'utf8'));
const nl = JSON.parse(fs.readFileSync(path.join(qml, 'i18n/nl.json'), 'utf8'));
function adapter(catalog) {
    const context = vm.createContext({ qsTranslate: (context, text) => catalog[text] ?? text });
    vm.runInContext(source, context);
    return context;
}
const english = adapter(en),
    dutch = adapter(nl),
    polish = adapter({});
assert.equal(english.error('Nie znaleziono karty.'), 'Tab not found.');
assert.equal(dutch.error('Nieprawidłowe hasło główne.'), 'Onjuist hoofdwachtwoord.');
assert.equal(
    english.error('Nie można odczytać /tmp/%2: disk full'),
    'Cannot read /tmp/%2: disk full'
);
assert.equal(
    english.error('Nieobsługiwane polecenie: <a>%1</a>'),
    'Unsupported command: <a>%1</a>'
);
assert.equal(english.error('unknown raw error'), 'unknown raw error');
assert.equal(english.error(null), '');
assert.equal(polish.error('Pole abc musi być tekstem.'), 'Pole abc musi być tekstem.');
assert.equal(english.tabTitle({ url: 'oriel://newtab', title: 'Nowa karta' }), 'New tab');
assert.equal(dutch.tabTitle({ url: 'https://example.test/', title: 'Nowa karta' }), 'Nowa karta');
assert.equal(
    english.tabTitle({ url: 'https://example.test/', title: 'Ładowanie…', loading: true }),
    'Loading…'
);
assert.equal(
    english.tabTitle({ url: 'https://example.test/', title: 'Ładowanie…', loading: false }),
    'Ładowanie…'
);
console.log('11 UI adapter assertions passed');
