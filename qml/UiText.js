.pragma library
function error(value) {
    if (value === undefined || value === null || value === '') return '';
    const text = String(value);
    const exact = qsTranslate('OrielUI', text);
    if (exact !== text || text.length > 16384) return exact;
    for (let i = 0; i < errorTemplates.length; ++i) {
        const row = errorTemplates[i];
        const match = row[0].exec(text);
        if (match) {
            const translated = qsTranslate('OrielUI', row[1]);
            return translated.replace(/%([1-9][0-9]*)/g, function (token, index) {
                return Number(index) < match.length ? match[Number(index)] : token;
            });
        }
    }
    return text;
}

function tabTitle(tab) {
    if (!tab) return qsTranslate('OrielUI', 'Nowa karta');
    const url = String(tab.url || '');
    if (
        !tab.title ||
        (tab.title === 'Nowa karta' &&
            (url === 'oriel://newtab' || url === 'oriel://home' || url === 'glass://newtab'))
    )
        return qsTranslate('OrielUI', 'Nowa karta');
    if (tab.loading && tab.title === 'Ładowanie…') return qsTranslate('OrielUI', 'Ładowanie…');
    return tab.title;
}

const errorTemplates = [
    [new RegExp('^Zapis\\ wstrzymany:\\ ([\\s\\S]*?)$'), 'Zapis wstrzymany: %1'],
    [new RegExp('^Nieobsługiwane\\ polecenie:\\ ([\\s\\S]*?)$'), 'Nieobsługiwane polecenie: %1'],
    [
        new RegExp('^Zmiany\\ nie\\ zostały\\ zapisane:\\ ([\\s\\S]*?)$'),
        'Zmiany nie zostały zapisane: %1'
    ],
    [new RegExp('^Pole\\ ([\\s\\S]*?)\\ musi\\ być\\ tekstem\\.$'), 'Pole %1 musi być tekstem.'],
    [
        new RegExp('^Pole\\ ([\\s\\S]*?)\\ musi\\ być\\ wartością\\ logiczną\\.$'),
        'Pole %1 musi być wartością logiczną.'
    ],
    [
        new RegExp('^Pole\\ ([\\s\\S]*?)\\ musi\\ być\\ skończoną\\ liczbą\\.$'),
        'Pole %1 musi być skończoną liczbą.'
    ],
    [
        new RegExp('^Protokół\\ ([\\s\\S]*?)\\ nie\\ jest\\ dozwolony\\ w\\ pasku\\ adresu\\.$'),
        'Protokół %1 nie jest dozwolony w pasku adresu.'
    ],
    [
        new RegExp('^Ustawienie\\ ([\\s\\S]*?)\\ wymaga\\ wartości\\ logicznej\\.$'),
        'Ustawienie %1 wymaga wartości logicznej.'
    ],
    [new RegExp('^Nieobsługiwane\\ ustawienie:\\ ([\\s\\S]*?)$'), 'Nieobsługiwane ustawienie: %1'],
    [
        new RegExp(
            '^Katalog\\ danych\\ jest\\ już\\ używany\\ przez\\ inną\\ instancję\\ albo\\ nie\\ można\\ go\\ zablokować:\\ ([\\s\\S]*?)$'
        ),
        'Katalog danych jest już używany przez inną instancję albo nie można go zablokować: %1'
    ],
    [
        new RegExp('^Nie\\ można\\ odczytać\\ ([\\s\\S]*?):\\ ([\\s\\S]*?)$'),
        'Nie można odczytać %1: %2'
    ],
    [new RegExp('^Nieprawidłowy\\ plik\\ stanu:\\ ([\\s\\S]*?)$'), 'Nieprawidłowy plik stanu: %1'],
    [
        new RegExp('^Nieprawidłowy\\ zapis\\ ([\\s\\S]*?):\\ ([\\s\\S]*?)$'),
        'Nieprawidłowy zapis %1: %2'
    ],
    [
        new RegExp(
            '^Nie\\ można\\ bezpiecznie\\ odczytać\\ danych\\ Oriel\\.\\ Zachowano\\ istniejące\\ pliki\\ bez\\ zmian\\.\\ Plik\\ główny:\\ ([\\s\\S]*?)\\.\\ Kopia:\\ ([\\s\\S]*?)\\.$'
        ),
        'Nie można bezpiecznie odczytać danych Oriel. Zachowano istniejące pliki bez zmian. Plik główny: %1. Kopia: %2.'
    ],
    [
        new RegExp('^Nie\\ można\\ zachować\\ uszkodzonego\\ pliku:\\ ([\\s\\S]*?)$'),
        'Nie można zachować uszkodzonego pliku: %1'
    ],
    [
        new RegExp('^Nie\\ można\\ uruchomić\\ odczytu\\ profilu:\\ ([\\s\\S]*?)$'),
        'Nie można uruchomić odczytu profilu: %1'
    ],
    [
        new RegExp(
            '^Nie\\ udało\\ się\\ dokończyć\\ zapisu\\.\\ Okno\\ pozostaje\\ otwarte:\\ ([\\s\\S]*?)$'
        ),
        'Nie udało się dokończyć zapisu. Okno pozostaje otwarte: %1'
    ],
    [
        new RegExp('^Nie\\ można\\ uruchomić\\ sejfu:\\ ([\\s\\S]*?)$'),
        'Nie można uruchomić sejfu: %1'
    ],
    [new RegExp('^Brak\\ pola:\\ ([\\s\\S]*?)$'), 'Brak pola: %1']
];
