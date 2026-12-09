# Aktualizacja źródeł przez curl

`scripts/update-source.py` aktualizuje rozpakowane źródła Oriel w obecnym
katalogu. Dzięki temu lokalny SDK Qt i cache Cargo zachowują dotychczasowe
ścieżki. Skrypt obsługuje poprzednią poprawkę WASM (`85388d0c90dd`) oraz
aktualizację uwierzytelniania (`5d9f06ab7857`) oraz używaną aktualizację
uwierzytelniania i wydajności (`a25506e51f89`). Ponowne uruchomienie dla
dokładnie tej samej wersji jest dozwolone.

Komenda przekazana z aktualizacją pobiera skrypt przez `curl` do katalogu
tymczasowego, sprawdza jego SHA-256 i uruchamia go z pełnym identyfikatorem
commitu oraz drzewa Git. Nie należy zastępować tych wartości nazwą gałęzi
ani uruchamiać skryptu bez sprawdzenia jego sumy. Wartości są podawane przy
konkretnej opublikowanej paczce, ponieważ identyfikator końcowego commitu
nie istnieje przed jej zapisaniem.

Potrzebny jest Python 3.11 lub nowszy. Jeśli polecenie `python3` wskazuje
starszy interpreter, skrypt sprawdza istniejące instalacje Homebrew i
wersjonowane polecenia Pythona, tak jak przygotowanie SDK. Wybrany
interpreter zostaje przekazany również do budowania przez `ORIEL_PYTHON`.
Skrypt nie instaluje Pythona. Jawnie ustawione `ORIEL_PYTHON` ma pierwszeństwo.

Skrypt pobiera archiwum z publicznego repozytorium `xerbeusz/Oriel` oraz
małe inwentarze poprzednich wersji z API GitHuba. Przed zmianą plików
odtwarza identyfikatory obiektów Git z nazw, trybów i zawartości. Sprawdza
również aktualne źródła. Nie opiera zgody na aktualizację na samym
istniejącym manifeście. Zmodyfikowane źródła, niepasująca baza lub
kolidujący nowy plik zatrzymują aktualizację.

Zawartość `target`, `.build-tools`, `dist` i inne pliki spoza deklarowanego
drzewa źródeł pozostają w obecnym katalogu. Zmieniane pliki otrzymują kopię
w podkatalogu `files` wskazanej kopii w `.oriel-update-backups`. Błąd podczas zastępowania plików powoduje ich
odtworzenie. Nie jest to atomowa zamiana całego katalogu: po utracie
zasilania lub wymuszonym zakończeniu procesu może być potrzebne
odtworzenie plików z podanej kopii. Należy zakończyć równoległą edycję i
budowanie tych samych źródeł przed aktualizacją.

Po sprawdzeniu nowego drzewa powstaje dokładny `SOURCE-MANIFEST.json`.
Repozytoria z `.git` są odrzucane — aktualizuj je normalnym przepływem Git.

Opcja `--build` sprawdza Node.js przed zmianą źródeł, a po udanej
aktualizacji uruchamia `bash scripts/build-macos.sh` w tym samym katalogu.
Obowiązkowa obserwacja aplikacji trwa 180 sekund; dodatkowy automatyczny
test 15-minutowy pozostaje wyłączony. Jeśli sama kompilacja się nie uda,
aktualne źródła zostają na miejscu. Po rozwiązaniu wskazanego problemu
wystarczy ponownie uruchomić `bash scripts/build-macos.sh`.

## Aktualizacja używanej aplikacji

`scripts/update-installed-macos.sh COMMIT TREE UPDATER_SHA256` obsługuje
cały proces na macOS: wybór obecnego folderu źródeł i aplikacji, pobranie
zweryfikowanego aktualizatora, kompilację oraz zastąpienie wybranej aplikacji.
W instrukcji konkretnej aktualizacji należy przypiąć pełny commit skryptu
instalacyjnego oraz przekazać pełne identyfikatory źródeł i SHA-256
`update-source.py` z tego commitu. Parametry nie przyjmują nazw gałęzi.

Oriel musi być zamknięty. Skrypt zachowuje obecny folder danych, profile,
historię i sejf oraz istniejące cache kompilacji. Dopiero po pomyślnych
testach nowego kandydata i weryfikacji podpisu kopiuje go do tego samego
katalogu co wybrana aplikacja. Poprzednią aplikację przenosi do osobnej
kopii zapasowej, a nową uruchamia w dotychczasowym miejscu. Nie powstaje
druga docelowa instalacja.

Błąd drugiej operacji przenoszenia, końcowej weryfikacji lub przerwanie
przez INT/TERM powoduje próbę przywrócenia poprzedniej aplikacji. Jeśli
inna operacja zmieniła w międzyczasie aplikację, skrypt zachowuje ją oraz
pliki potrzebne do odzyskania. Ścieżka kopii i logu jest wypisywana w
terminalu. Wymuszone zakończenie procesu lub utrata zasilania pomiędzy
operacjami przenoszenia może wymagać ręcznego przywrócenia kopii.
