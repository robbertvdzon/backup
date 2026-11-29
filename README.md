# Archief

Native SwiftUI-app voor macOS 13+, Apple silicon en Intel.

## Lokale ontwikkelversie 0.14.2

- Het **mappenscherm** indexeert `~/data`, bewaart keuzes en toont per map
  **Totaal**, **Lokaal**, **SSD** en **Archief**. Totaal telt een bestand per relatief pad eenmaal. De SSD-kolom omvat ook de archiefmap. Een gedeeltelijk vinkje betekent
  dat submappen zijn geselecteerd. Het doel is minder dan 600 GB.
- **Scan mappen** vergelijkt de werkmap en de SSD. Bij lokaal werken geeft **Gelijk** aan dat de inhoud en aanmaak- en wijzigingstijden bij de scan overeenkwamen. Een blauwe stip markeert een wijziging sinds de vorige scan en verdwijnt zodra de map **Gelijk** is.
- Het rechterpaneel toont echte bestanden. Dubbelklikken opent afbeeldingen
  intern en andere bestanden met de standaardapp.
- De werkmap is altijd zichtbaar. De archiefinhoud staat standaard in dezelfde boom. Met **Verberg gearchiveerde folders** kun je die inhoud verbergen. De app onthoudt je keuze. Rode archiefdoosjes en tekst markeren gearchiveerde mappen. Kies de SSD,
  start het achtergrondproces en schakel archiveren in via Instellingen.
- In de eerste fase blijven projecten op de SSD. Archiveren verplaatst
  mappen binnen die SSD naar `archief`, met behoud van relatieve paden.
- De aparte migratieactie maakt van de huidige `~/data`-symlink een
  gecontroleerde lokale werkmap. `~/externeSSD` wordt de toegang tot de SSD.
- Daarna synchroniseert het gebruikersproces actieve werkbestanden met de
  beschikbare SSD. Status toont achterstand, voortgang en laatste sync.
- In **Instellingen → Werkplek** kies je hoe vaak de werkmap en het archief worden gescand. Met **Synchroniseer na de scan** worden gevonden wijzigingen direct naar de gekoppelde SSD gekopieerd.
- Herstellen brengt archiefmappen terug naar hun oorspronkelijke actieve pad,
  en tijdens lokaal werken ook naar de interne schijf.
- **Activiteit** toont sessies, logs en hervatten na een fout.
- De oude spiegelagent wordt bij het openen afgemeld. De nieuwe worker
  gebruikt een eigen registratie en blijft aanvankelijk uitgeschakeld.

In de opgeslagen index kun je ook zonder SSD archiveren en terugzetten
plannen. Bevestigde opdrachten verschijnen onder Activiteit en wachten op
de ingestelde SSD. Na zeven dagen zonder succesvolle werkmapsync meldt de
worker dit dagelijks, mits macOS meldingen toestaat. Een vergelijking met
de aangesloten SSD zonder achterstand telt als geslaagde sync.

### Testen zonder SSD

Open **Instellingen → Open testomgeving**. De simulatie draait zolang het
testvenster open is en hervat de wachtrij bij heropenen. Alle voorbeelden,
keuzes en opdrachten staan in `~/Library/Application Support/Archief Testomgeving`.
Het testdoel van 600 kB maakt dezelfde ruimtegrens zichtbaar met drie kleine
TIFF-affiches. De echte werkmap heeft een grens van 600 GB.

Onder **Instellingen → Eigen testmappen** kies je zelf twee bestaande
mappen. Kies **Bewaar mappen** na het wijzigen van de paden. Bij een SSD-map
`~/data/ssd` en een werkpad `~/data/data` dat via een symlink naar de SSD
wijst, begint de test op de SSD. De bevestigde migratie maakt op dat werkpad
een lokale kopie van de actieve bestanden. Bij twee afzonderlijke mappen,
bijvoorbeeld `~/ssd` en `~/data`, begint de test direct in de lokale fase.
Voor beide opstellingen geldt de grens van 600 GB. De eerste scan toont de
achterstand. Met **Synchroniseer nu** onderin het hoofdscherm of in **Activiteit** start je een kopie, of je
schakelt in Instellingen automatisch kopiëren in. Loskoppelen simuleert
onbeschikbaarheid. Een reset brengt de voorbeeldsessie terug en bewaart de
bestanden in beide gekozen mappen.

Met de ingebouwde voorbeelden doorloop je ook de overgang vanaf de SSD:

1. Markeer bijvoorbeeld **Muziekschool → Zomerconcert**. Bekijk het affiche
   in het rechterpaneel en de resterende ruimte boven de lijst.
2. Schakel archiveren in onder het tandwiel. Koppel de test-SSD los met de
   schakelaar bovenin. Bevestig **Archiveer selectie** en koppel weer aan.
3. Kies in Instellingen **Overgang naar lokaal werken** en bevestig.
4. Koppel opnieuw los. Zet **Verberg gearchiveerde folders** uit, markeer Zomerconcert en
   kies **Zet terug in werkmap**. Koppel weer aan en controleer de werkmap.
5. Open de testwerkmap in Finder via Instellingen om een bestand te wijzigen.
   **Activiteit** toont de synchronisatie. Met een losgekoppelde test-SSD kun je
   in Instellingen acht dagen zonder sync simuleren. Sta macOS-meldingen toe
   om ook de systeemmelding te zien.
6. **Instellingen → Begin opnieuw** vervangt na bevestiging de volledige
   oefensessie door de oorspronkelijke bestanden.

Sluit betrokken projecten vóór verplaatsen, herstellen of migreren.
Backblaze en Syncthing hebben voorlopig de status onbekend.

Zie [BACKUP-SPECS.md](BACKUP-SPECS.md) voor fasen, controles en foutafhandeling.

## Bouwen en controleren

```sh
./macos/test.sh
ARCHIEF_START_IN_TEST=1 ./macos/build.sh /tmp/archief-local-build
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
