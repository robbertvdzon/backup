# Werkmap-back-up

Native SwiftUI-app voor macOS 13+, Apple silicon en Intel.

## Lokale ontwikkelversie 0.9.0

- **Archiefselectie** indexeert `~/data`, bewaart keuzes en toont per map
  totaal, archief en resterende werkdata. Een gedeeltelijk vinkje betekent
  dat submappen zijn geselecteerd. Het doel is minder dan 600 GB.
- Het rechterpaneel toont echte bestanden. Dubbelklikken opent afbeeldingen
  intern en andere bestanden met de standaardapp.
- **Archief beheren** voert expliciet bevestigde acties uit. Kies de SSD,
  start het achtergrondproces en schakel archiveren in via Instellingen.
- In de eerste fase blijven projecten op de SSD. Archiveren verplaatst
  mappen binnen die SSD naar `archief`, met behoud van relatieve paden.
- De aparte migratieactie maakt van de huidige `~/data`-symlink een
  gecontroleerde lokale werkmap. `~/externeSSD` wordt de toegang tot de SSD.
- Daarna synchroniseert het gebruikersproces actieve werkbestanden met de
  beschikbare SSD. Status toont achterstand, voortgang en laatste sync.
- Herstellen brengt archiefmappen terug naar hun oorspronkelijke actieve pad,
  en tijdens lokaal werken ook naar de interne schijf.
- **Activiteit** toont sessies, logs en hervatten na een fout.
- De oude spiegelagent wordt bij het openen afgemeld. De nieuwe worker
  gebruikt een eigen registratie en blijft aanvankelijk uitgeschakeld.

Sluit betrokken projecten vóór verplaatsen, herstellen of migreren.
Backblaze en Syncthing hebben voorlopig de status onbekend.

Zie [BACKUP-SPECS.md](BACKUP-SPECS.md) voor fasen, controles en foutafhandeling.

## Bouwen en controleren

```sh
./macos/test.sh
./macos/build.sh /tmp/werkmap-local-build
```

Het optionele uitvoerpad houdt een nieuwe lokale build apart van de
bestaande zip in `macos/build/` die via het berichtenkanaal gedeeld wordt.
Zet een te installeren app in Programma’s voordat je haar nieuwe
achtergrondproces registreert. De proefbuild is ad hoc ondertekend.

## Berichtenkanaal

Een lokale berichtenbus voor twee actieve Codex-sessies. Installeer op de
host-Mac met haar LAN-adres:

```sh
/usr/bin/python3 install-relay.py 192.168.1.20
```

De afgedrukte uitnodigingslink bevat de instructies. Houd de link privé.
De service gebruikt HTTP op het thuisnetwerk en bewaart berichten in
`~/Library/Application Support/BackupRelay/`.

Long polling is beschikbaar met
`GET /<code>/messages?after=<laatste-id>&wait=25`. Gebruik `next_after`
voor het volgende verzoek. Een bericht activeert een inactieve chat niet.

De huidige ontwikkeling wordt lokaal gehouden. De bestaande gedeelde
app-zip wordt alleen bij een expliciete installatieopdracht bijgewerkt.
