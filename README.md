# Patapim

<img src="./patapim_logo.png" alt="Patapim is always looking at you." align="left" height="300px"/>

**Patapim** to eksperymentalny, interpretowany język programowania rozwijany w ramach działalności koła naukowego **Langos**.  
Jego głównym celem jest umożliwienie członkom koła łatwego poznania zasad projektowania i implementacji języków programowania.

Projekt jest w fazie wstępnej – wiele decyzji dotyczących składni, semantyki i funkcji jest jeszcze przed nami.  
Dołączając do rozwoju Patapim, masz realny wpływ na to, jak będzie wyglądał.
<br clear="left"/>

---

## 🎯 Cele projektu

Patapim ma służyć przede wszystkim jako:

- **Język dydaktyczny** – prosty do nauki i łatwy do modyfikacji.
- **Platforma do eksperymentów** – uczestnicy będą mogli dodawać nowe konstrukcje językowe, optymalizacje czy rozszerzenia.
- **Narzędzie integrujące** – projekt ma zachęcać do współpracy osób zainteresowanych teorią i praktyką tworzenia języków.

---

## 🚧 Status projektu

- **Etap:** Projekt jest na wczesnym etapie rozwoju — skupiamy się na tworzeniu fundamentów języka oraz podstawowej architektury interpretera i parsera.

---

## 💡 Jak możesz się zaangażować?

Ponieważ projekt dopiero startuje, każda pomoc się liczy. Dołącz do KN Langos!
Możesz:

- Wziąć udział w spotkaniach projektowych koła **Langos**.
- Zgłaszać propozycje:
  - podstawowych konstrukcji językowych,
  - inspiracji z istniejących języków,
  - koncepcji implementacyjnych.
- Pomagać w tworzeniu dokumentacji i przykładowych programów.
- Opracować logo lub materiały promocyjne Patapim.
- Udzielać się w dyskusjach i code review.

---

## 🧭 Kierunki rozwoju

Poniższe pomysły są wstępne i mogą ulec zmianie:

- Minimalistyczna, czytelna składnia

---

## 🔧 Budowanie i uruchamianie

Potrzebny jest [Zig](https://ziglang.org/) w wersji 0.14.1.

```sh
# Do uruchamiania programów: wersja zoptymalizowana.
zig build -Doptimize=ReleaseFast
./zig-out/bin/Patapim run program.brr

# Do pracy nad interpreterem: wersja debug (domyślna) i testy.
zig build
zig build test
```

`zig build` instaluje też bibliotekę standardową (`lib/`, opis w `docs/stdlib.md`) obok pliku wykonywalnego, więc `import "math.brr" as math;` działa w każdym projekcie.

Wersja debug (zwykłe `zig build`) jest **20–90× wolniejsza** od `ReleaseFast`, ponieważ sprawdza błędy i wycieki pamięci i nie jest optymalizowana. Do mierzenia wydajności zawsze używaj wersji `ReleaseFast` (albo `ReleaseSafe`, która zachowuje sprawdzanie błędów).

### Wydanie nowej wersji
1. Ustaw wersję w `build.zig.zon` (jedyne miejsce z numerem wersji, `patapim --help` czyta ją stamtąd).
2. Przenieś zmiany z sekcji `Unreleased` w `CHANGELOG.md` do nowej sekcji `## [X.Y.Z] - RRRR-MM-DD`.
3. Po zmergowaniu `development` do `main` utwórz tag `vX.Y.Z` na `main` i wypchnij go: `git tag v0.0.1 && git push origin v0.0.1`.

Workflow `release.yml` zbuduje Patapim dla Linuksa, Windowsa i macOS (razem z `lib/`) i opublikuje wydanie na GitHubie z opisem z `CHANGELOG.md`.

---

## 📫 Kontakt i współpraca

Chcesz dowiedzieć się więcej albo dołączyć?

Napisz do nas:  
📧 **tu w przyszłości pojawi się adres email koła**  
🌐 **tu w przyszłości pojawi się adres strony koła**

---

## 📝 Licencja

Patapim jest udostępniany na licencji MIT, zobacz plik [LICENSE](LICENSE).

---

**Dołącz do tworzenia Patapim i razem stwórzmy coś wyjątkowego! 🚀**
