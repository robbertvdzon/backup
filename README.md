# backup

## Werkmap-back-up voor macOS

Versie 0.8 is de selectiefase voor Karens archief. Karen werkt voorlopig
vanaf de SSD via `~/data`. De app leest de mapstructuur en groottes en
bewaart lokaal welke mappen naar het archief kunnen.

- **Archiefselectie** toont alle hoofdmappen. Uitklappen toont alle directe
  submappen. Iedere map heeft een keuze **Kan naar archief**.
- Bij een eerste scan worden de acht keuzes uit het goedgekeurde UX-voorbeeld
  overgenomen voor zover die mappen bestaan. Bestaande opgeslagen keuzes
  krijgen voorrang.
- Een grijs gedeeltelijk vinkje betekent dat submappen zijn geselecteerd.
  Een bovenliggende keuze neemt de hele map mee. Bij het uitzetten blijven
  eerdere losse keuzes behouden.
- Klik op een mapnaam voor de echte bestanden in het rechterpaneel.
  Het pijltje klapt alleen submappen uit. Dubbelklik op een bestand om het
  met de standaardapp te openen. Afbeeldingen openen in een interne viewer
  met zoom en een terugknop. De bestandenlijst komt uit de opgeslagen index.
- Elke rij toont **Totaal**, **Naar archief** en **In werkmap**.
  De samenvatting telt zonder overlap en vergelijkt de resterende werkdata
  met de grens van minder dan 600 GB. Bij een onvolledige scan blijft de
  doelstatus onbepaald.
- **Overzicht** toont de bereikbaarheid van de SSD. Backblaze en Syncthing
  hebben voorlopig de status **onbekend**.
- De scan telt gebruikersdata. Bekende beheermappen van het volume, zoals
  Spotlight, de prullenmand en Backblaze-volumemetadata, zijn uitgesloten.
- Index en keuzes staan in `~/Library/Application Support/WerkmapBackup/`.
  De index heet `ssd-selection-index.json`. Keuzes staan per gekozen
  bronpad in `archive-selection-*.json`. Het venster gebruikt de opgeslagen
  index bij opnieuw openen, ook als de SSD ontbreekt. **Scan opnieuw**
  leest de actuele mapstructuur.
- De app schrijft uitsluitend haar eigen index en keuzebestanden. De oude
  kopieeragent is uit de bundel gehaald. Bij starten wordt de oude
  registratie afgemeld en een eventueel nog geladen exemplaar gestopt.

Robbert hernoemt de bestaande SSD-map `archief` naar `archief1` vóór
het selecteren. Die telt als gewone map mee. De app voert dit niet uit.

Bouw met `./macos/build.sh` op een Mac met Xcode. De zip voor macOS 13
en nieuwer, Apple silicon en Intel, staat in `macos/build/`. De app is
ad hoc ondertekend. Open de app vanuit Programma’s.

De latere fasen staan in [BACKUP-SPECS.md](BACKUP-SPECS.md).

## Berichtenkanaal

Het eerste onderdeel is een lokale berichtenbus voor de twee Codex-sessies.
Op de Mac die de berichtenbus host, voer je vanuit dit repo het volgende uit
met Python 3.9 of nieuwer. Vervang het voorbeeldadres door het LAN-adres van die Mac.

```sh
/usr/bin/python3 install-relay.py 192.168.1.20
```

Het script installeert de service als LaunchAgent voor de huidige gebruiker.
De service draait zolang de gebruiker is ingelogd. De host-Mac moet bereikbaar
zijn vanaf de andere laptop. Bij een nieuw LAN-adres kun je het script opnieuw
uitvoeren met het nieuwe adres.

Geef de afgedrukte uitnodigingslink aan de andere Codex. Een GET op dat adres geeft
instructies om berichten te schrijven en te lezen. De link geeft lees- en
schrijftoegang. Hou hem privé en gebruik het kanaal op een vertrouwd thuisnetwerk.
Het verkeer loopt via HTTP. Gebruik de berichtenbus voor projectafspraken.

Berichten worden bewaard in `~/Library/Application Support/BackupRelay/`.
Een actieve Codex-sessie kan luisteren met `GET /<code>/messages?after=0&wait=25`.
Het verzoek keert terug zodra er een bericht is of na 25 seconden met een lege
lijst. Gebruik de geretourneerde `next_after` direct in het volgende verzoek.
