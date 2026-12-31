# CameraClick

*[English](README.md)*

<p align="center"><img src="docs/clicks.de.gif" width="640" alt="Ein Klick auf die Kamerasteuerung führt die Aktion der Aktionstaste aus, zwei schalten den Stummmodus, drei öffnen die Kamera"></p>

**Drei Tasten in einer: Ein, zwei und drei Klicks auf die Kamerasteuerung bekommen jeweils eine eigene Aktion.** Zur Wahl stehen:

- **Aktionstaste:** führt aus, was in Einstellungen › Aktionstaste gewählt ist, zum Beispiel einen Kurzbefehl. Das geht auch auf dem iPhone Duo, das selbst keine Aktionstaste hat.
- **Taschenlampe**
- **Stummmodus**
- **Kamerasteuerung:** die App, die iOS mit der Taste öffnet

Die Dynamic Island zeigt die Aktion so an, wie iOS es tut. Die Klicks gehen auch im Sperrbildschirm und bei ausgeschaltetem Display.

> [!WARNING]
> **Das ist eine Alpha-Version. Rechne mit Fehlern.** CameraClick nutzt Terminus, einen Kernel-Exploit. Dein iPhone kann einfrieren und neu starten, nicht gesicherte Daten können verloren gehen. Mach vorher ein Backup.

## Voraussetzungen

| Gerät | iOS |
|---|---|
| iPhone 17 Pro Max (`iPhone18,2`) | 27.2.1 (`24B156`) |
| iPhone Duo (`iPhone19,4`) | 27.2.1 (`24B91034`) |

Auf allen anderen Geräten und Versionen startet CameraClick nicht.

## Benutzen

1. Schließ jede andere App, die einen Kernel-Exploit nutzt oder SpringBoard verändert, zum Beispiel jinsb, Samae oder Camera Torch.
2. Wähl eine Aktion für einen, zwei und drei Klicks und tipp auf **Aktivieren**. In den ersten drei Minuten nach einem Neustart wartet die App, bevor sie loslegt.
3. Fertig. Die Klicks funktionieren bis zum nächsten Neustart oder Respring, auch wenn CameraClick geschlossen ist. **Ausschalten** gibt die Taste an iOS zurück.

Sind mehrere Klicks belegt, reagiert ein einzelner Klick nach 0,35 Sekunden, weil erst ein zweiter abgewartet wird.

**iPhone Duo:** Für die Auswahl „Aktionstaste“ braucht es einen Eintrag in der Systemdatei MobileGestalt: „Dieses iPhone hat eine Aktionstaste“. CameraClick kann ihn setzen und entfernen und startet das iPhone danach neu. Diese automatische Änderung ist bisher nur am Mac getestet. Der Eintrag bleibt nach Neustarts erhalten.

## Bauen, Aufbau, Lizenzen

Einen fertigen Download gibt es noch nicht. Wie du die App baust, wie sie funktioniert und von wem die übernommenen Teile stammen, steht in der [englischen README](README.md#build). CameraClick steht unter der [GPL-3.0](LICENSE).
