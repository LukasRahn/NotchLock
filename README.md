<div align="center">

# NotchLock •ᴗ•

**Sperrt Tastatur, Maus und Gesten – direkt aus der Notch.**<br>
Für Katzen auf der Tastatur, Kinder vorm Video oder zum Putzen.

<img src="docs/demo.gif" width="560" alt="NotchLock: Notch aufklappen, sperren, Countdown, gesperrt">

[**⬇ Download**](https://github.com/LukasRahn/NotchLock/releases/latest) · macOS 14+ · Apple Silicon

</div>

## So geht's

1. Maus auf die Notch → Einstellungen klappen auf
2. **Sperren** klicken (oder **⌃⌥⌘L**) → 3 · 2 · 1 → gesperrt
3. **⌃⌥⌘L** drücken → wieder frei

✨ **Putz-Modus:** sperrt alles für genau 1 Minute.

## Du kannst dich nicht aussperren

| Was passiert | Ergebnis |
|---|---|
| App stürzt ab, wird beendet, Mac startet neu | sofort entsperrt |
| ⌃⌥⌘L | entsperrt immer – auch im Passwort-Modus |
| Notfall-Timeout läuft ab | entsperrt – ohne Timeout und Ruhezustand-Entsperren gelten trotzdem 60 min |
| Deckel zu, Ruhezustand, Sperrbildschirm | entsperrt (abschaltbar) |

> Kindersicherung, **kein** Diebstahlschutz. Wenn du weggehst: ⌃⌘Q.

## Installation

1. [`NotchLock.zip`](https://github.com/LukasRahn/NotchLock/releases/latest) laden, entpacken, nach **Programme** ziehen.
2. Die App ist nicht von Apple notarisiert. Beim ersten Start einmal freigeben:
   **Systemeinstellungen → Datenschutz & Sicherheit → „Trotzdem öffnen“**
   – oder im Terminal: `xattr -dr com.apple.quarantine /Applications/NotchLock.app`
3. Beim ersten Sperren **Bedienungshilfen** erlauben.

<details>
<summary><b>Einstellungen</b></summary>
<br>
<img src="docs/settings.png" width="420" alt="Einstellungen">

- **Tastatur / Maus & Scrollen / Gesten** – was gesperrt wird
- **Notfall-Timeout** – Aus, 5, 15, 30, 60 min
- **Master-Key** – ⌃⌥⌘L oder ein blind getipptes Passwort (Groß/klein egal, nur als Hash gespeichert)
- **Ruhezustand entsperrt**, **Bei Anmeldung starten**
</details>

<details>
<summary><b>Selbst bauen</b></summary>
<br>

Nur Command Line Tools nötig, kein Xcode:

```sh
./build.sh && open NotchLock.app
```

Ad-hoc signierte Builds verlieren nach jedem Build den Bedienungshilfen-Zugriff (`tccutil reset Accessibility local.notchlock`). Dauerhaft: in der Schlüsselbundverwaltung ein Code-Signing-Zertifikat „NotchLock Dev“ anlegen – `build.sh` nutzt es automatisch.
README-Bilder neu erzeugen: `tools/render.sh`
</details>
