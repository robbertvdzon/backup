# backup

## Werkmap-back-up voor macOS

Eerste SwiftUI-versie voor macOS 13 of nieuwer, voor Apple silicon en Intel.
Open `Werkmap-back-up.app` uit de zip of zet de app in Programma’s.

- De standaardbron is `~/werkmap` en de standaardbestemming is
  `/Volumes/data/werkmap-backup`. Kies in de app zo nodig de juiste werkmap
  en externe schijf. Na het kiezen herkent de app de schijf aan de volume-UUID.
- De controle toont of een locatie ontbreekt, onleesbaar of leeg is, of
  zichtbare bestanden bevat.
- De werkmap toont de totale bestandsgrootte, inclusief submappen en
  verborgen bestanden. De datum van de laatste geslaagde SSD-back-up blijft
  onbekend totdat het back-upproces een voltooiing kan melden.
- Backblaze en Syncthing tonen gemarkeerde demostatussen. Je kunt de echte
  mapstatus opnieuw controleren met **Vernieuwen**.
- Kies de externe SSD en klik op **Activeer SSD-back-up** om het aparte
  achtergrondproces in te schakelen. macOS kan om toestemming vragen.
  De agent controleert bij het aansluiten van de SSD en daarna elk uur.
  Bij het aansluiten opent hij ook het venster. **Start back-up** vraagt
  meteen een controle aan. Het venster mag tijdens het kopiëren dicht.
- De agent onderhoudt één spiegel in `werkmap-backup`. Nieuwe en gewijzigde
  bestanden gaan naar de SSD. Verwijderingen in de werkmap gaan mee naar de
  spiegel. Bij de eerste synchronisatie blijft een eventuele bestaande,
  gevulde back-upmap intact onder een aparte naam naast de spiegel.
  Time Machine en Backblaze verzorgen de versiegeschiedenis.

Bouw de zip met `./macos/build.sh` op een Mac met de Xcode-toolchain.
De uitvoer staat in `macos/build/`. De proefbuild is ad hoc ondertekend.

### Archiefplanning

Tijdens de inrichting is de **archief-SSD** het vertrekpunt voor de
selectie van de eerste lokale werkmap. Na de inrichting is de **lokale
werkmap** de bron voor nieuwe projecten en wijzigingen. Die gaan dan van
werkmap naar SSD-archief. Daar blijven bestanden ook na lokaal opruimen
bewaard. Zie de [back-upspecificaties](BACKUP-SPECS.md#inrichting-en-dagelijks-gebruik).

Open **Archiefplanning…** om alle bestanden en mappen van de ingestelde
werkmap te bekijken. **Archiveren** neemt een bestand of een hele map op
in de planning. De samenvatting toont de huidige grootte, geplande
archiefgrootte en resterende grootte van de werkmap. Een aangevinkte map
neemt haar inhoud mee. Afzonderlijk geselecteerde submappen tellen één
keer mee en blijven geselecteerd als je de bovenliggende keuze uitzet.

De app bewaart de werkmapindex in `archive-work-index.json` en de keuzes
per werkmappad in `archive-selection-*.json`, onder
`~/Library/Application Support/WerkmapBackup/`. **Scan opnieuw**
actualiseert de index. De eerdere keuzes voor de SSD-inrichting blijven
beschikbaar in de oorspronkelijke bestanden. Het archiefplan wordt alleen
opgeslagen.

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
