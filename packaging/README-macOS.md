# Budowanie Oriel na macOS

## Wymagania

- macOS 14.4 lub nowszy i natywny Terminal bez Rosetty. Głównym celem jest Apple Silicon. Działanie na macOS 14.4 i na Macach z procesorem Intel wymaga potwierdzenia na tych urządzeniach.
- Apple Command Line Tools z kompilatorem i macOS SDK, instalowane poleceniem `xcode-select --install`.
- Rust zainstalowany przez rustup. Plik `rust-toolchain.toml` wybiera Rust 1.100.1.
- Python 3.11 lub nowszy dostępny jako `python3`.
- Node.js 18 lub nowszy dostępny jako `node` do obowiązkowych regresji uwierzytelniania. Instalator jest na [nodejs.org](https://nodejs.org/). Skrypt sprawdza ten warunek przed pobieraniem SDK i kompilacją.
- Internet podczas pierwszego przygotowania i kompilacji, aby pobrać narzędzia, SDK i zależności Cargo. Test kompilacji korzysta także z publicznych plików opisanych poniżej.

## Pierwsza kompilacja

W katalogu głównym rozpakowanych źródeł lub repozytorium uruchom:

```sh
bash scripts/setup-macos.sh --build
```

Skrypt używa kompletnego zainstalowanego Qt 6.12.x albo pobiera gotowe Qt 6.12.1 i Qt WebEngine 6.140.0 do `.build-tools/Qt`. Kompiluje aplikację Oriel, korzystając z gotowych bibliotek silnika. Kolejne kompilacje z gotowym SDK uruchomisz poleceniem:

```sh
bash scripts/build-macos.sh
```

Możesz podać ścieżkę do `qmake` ze swojego SDK przez `QMAKE`. Do wdrożenia aplikacji skrypt używa narzędzi z tego samego SDK. Jeżeli wybierasz konkretny interpreter przez `ORIEL_PYTHON`, przygotowanie i kompilacja użyją tego interpretera. Program linkujący nadal uruchamia `python3` z `PATH`.

Otwórz dokładną ścieżkę podaną po `PASS — standalone candidate:`. Zwykła lokalna kompilacja zapisuje sprawdzoną aplikację w unikalnym katalogu pod `~/Applications/Oriel Builds/`. ZIP aplikacji i rekord kompilacji mają ten sam identyfikator:

- `dist/Oriel-Browser-macOS-<arch>-<build-id>.zip`
- `dist/Oriel-Browser-macOS-<arch>-<build-id>.build.json`

Rekord zawiera m.in. SHA-256, architekturę, lokalne ścieżki i zakres sprawdzenia aplikacji po przeniesieniu. Domyślny podpis ad hoc służy do uruchomienia lokalnego. Jeżeli masz tożsamość Developer ID, możesz ją wskazać przez `ORIEL_SIGN_IDENTITY`. Publikacja binariów i notaryzacja Apple to osobne procedury. Informacje o dystrybucji zawierają [RELEASE-READINESS.md](../RELEASE-READINESS.md) i [ORIEL-RELEASE-NOTICES.md](../ORIEL-RELEASE-NOTICES.md).

## Obowiązkowy test przed zapisaniem ZIP-a

Po przeniesieniu podpisanej aplikacji skrypt uruchamia testy `oriel-core` (zapis, odtworzenie stanu, prywatność i aktualizacje pojedynczej karty), `oriel-translation` (modele, anulowanie i pełny transfer WASM przy małym buforze połączenia) oraz test tej konkretnej aplikacji w tymczasowym profilu. Sprawdza zmianę tytułu karty w tle, usypianie i wybudzanie, pobieranie plików, renderowanie tekstu PDF bezpośrednio i w ramce, również przez PDF.js, oraz dwukrotne tłumaczenie strony EN→PL i przywrócenie oryginału. Obserwacja trwa 180 sekund. Z gotowymi narzędziami i danymi przewidź około pięciu minut na część natywną oraz dodatkowy czas na testy Rust. Dłuższe pomiary na Macu i ocena wizualna pozostają osobnymi próbami.

Test alokacji zlicza żądania alokacji i realokacji oraz żądane bajty na wątku Rust wywołującym aktualizację. Wynik każdej operacji znajdziesz w `rebuild/core.log`; zużycie pamięci procesów Qt i Chromium, czas renderowania klatek oraz operacje dyskowe innych wątków wymagają osobnych pomiarów.

Etap `authentication` uruchamia przez Node.js regresje produkcyjnej logiki zapisu i uzupełniania haseł, nowych haseł, kodów jednorazowych, kontynuacji logowania między domenami, dialogów uwierzytelniania i zamykania okien dostawców. Wynik zapisuje w `rebuild/authentication.log`; niepowodzenie zatrzymuje pakowanie. Osobne testy integracyjne Qt sprawdzają rzeczywiste formularze HTTPS, szyfrowany sejf i wybór certyfikatu TLS — polecenia znajdują się w [ARCHITECTURE.md](../ARCHITECTURE.md). Wyniki testów logiki nie oznaczają sprawdzenia fizycznych kluczy, kart ani kont internetowych.

Przy pierwszej kompilacji skrypt pobiera **31 574 527 bajtów**: oficjalne archiwum npm `pdfjs-dist-5.4.624.tgz` oraz model, leksykon i słownik `enpl` z rejestru `assets/translation/translation-models.json`. Przed kompilacją bez dostępu do sieci skopiuj cztery pliki z gotowego katalogu `~/Library/Caches/OrielBuild/fixtures/` z poprzedniej kompilacji do takiego samego prywatnego katalogu (uprawnienia `0700`). Możesz też przygotować je samodzielnie. Zapisz każdy oryginalny plik jako `<sha256>.bin`. Suma archiwum PDF.js to `5c387457cd03cc2e7b9c9b1ed642e8148d1ba44c3b8e5b5b771526feb24b61b9`, a adresy, rozmiary i sumy pozostałych trzech plików podają pola `name`, `size` i `expectedSha256Hash` w sekcji `enpl`. Skrypt ponownie sprawdza długość i sumę każdego pliku przy każdym użyciu. Kompilacja offline wymaga również przygotowanego SDK i zależności Cargo.

Plik `rebuild/rebuild.json` w katalogu wypisanym przy `Build diagnostics` zawiera wyniki etapów, czasy i ścieżki do logów. Błąd zatrzymuje publikację ZIP-a i rekordu kompilacji. Po pomyślnym teście pole `advanced_rebuild` w `.build.json` zawiera sumę raportu oraz sumę przetestowanego programu.

## Archiwum kodu źródłowego

Aktualizacja istniejącego katalogu źródeł przez jedną komendę z `curl` jest
opisana w [update-source.md](update-source.md). Zachowuje lokalne narzędzia Qt
i cache kompilacji, weryfikuje pobrane źródła i uruchamia zwykły skrypt budowania.

Zwykła kompilacja działa po rozpakowaniu ZIP-a z zachowaniem uprawnień plików i uwzględnia lokalne zmiany. `SOURCE-MANIFEST.json` zapisuje identyfikatory commitu i drzewa Git oraz sumy kontrolne wyeksportowanych plików. `python3 scripts/check-source.py` (wymaga też Node.js) i integracyjny test uwierzytelniania sprawdzają zgodność z manifestem przed użyciem plików. Jeżeli edytujesz pliki, do tych kontroli użyj świeżo rozpakowanego archiwum albo kopii roboczej Git.

Odtwarzanie formatowania przez `scripts/format-preview.py` wymaga repozytorium Git z rewizją bazową. `scripts/release_audit.py` sprawdza pochodzenie i historię wydania w repozytorium Git.

## Opcjonalne testy lokalne

Podaj ścieżkę do aplikacji wypisaną przez skrypt, jeśli chcesz osobno powtórzyć krótką obserwację. Zwykłe budowanie i CI używają 180 sekund obserwacji; nie uruchamiają dodatkowego testu 15-minutowego. Każde uruchomienie używa osobnego tymczasowego profilu i nowego katalogu wyników.

```sh
app='/pełna/ścieżka/z-wyniku/Oriel Browser.app'
results=$(mktemp -d "${TMPDIR:-/tmp}/oriel-measure.XXXXXX")
python3 scripts/performance_smoke.py --app "$app" --seconds 180 --output "$results/short"
```

Test obejmuje karty i ich usypianie oraz wybudzanie, separację profili, pobieranie, anulowanie tłumaczenia, renderowanie PDF i końcowe sprzątanie. Opcjonalne testy z PDF.js i modelami tłumaczenia są oznaczane jako pominięte, gdy nie podasz odpowiednich danych testowych. Runner zapisuje SHA-256 uruchomionego programu i stan źródeł. Po edycji źródeł pozwala kontynuować test, zapisuje powód niezgodności i oznacza identyfikatory z manifestu jako deklarowane. Możesz dodać `--build-report` ze ścieżką do pasującego rekordu kompilacji. Sam manifest opisuje stan źródeł. [Szczegóły testów i pomiarów w Instruments](../docs/native-performance.md).

Test uwierzytelniania wymaga Qt, Rust i OpenSSL. Domyślnie kompiluje osobny program testowy z kopii źródeł:

```sh
export QMAKE="$(python3 scripts/find-qt-macos.py --project-root "$PWD")"
python3 scripts/full_app_auth_qt_test.py --work-dir "$results/auth"
```

Aby uruchomić testy Rust z natywnym Qt, użyj tego samego `QMAKE`:

```sh
cargo test --locked -p oriel-core -p oriel-translation -p oriel-desktop
cargo test --locked --release -p oriel-vault
```

Ręczne uruchomienie `.github/workflows/macos.yml` tworzy artefakty kompilacji w GitHub Actions. Zadania arm64 i x86_64 wymagają weryfikacji przed ogłoszeniem wsparcia w CI.

[Dokumentacja wdrażania Qt na macOS](https://doc.qt.io/qt-6/macos-deployment.html) · [Wdrażanie Qt WebEngine](https://doc.qt.io/qt-6/qtwebengine-deploying.html) · [CXX-Qt](https://kdab.github.io/cxx-qt/book/)
