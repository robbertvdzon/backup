# Werkmap, SSD en archief

Bijgewerkt op 29 november 2026. De lokale ontwikkelversie is 0.14.2.
De versie op Karens Mac en de bestaande download worden afzonderlijk bijgewerkt.

## Fasen

### Selecteren op de SSD

Karen werkt voorlopig op de SSD via `~/data`, de bestaande symbolische link
naar het externe volume. De app indexeert de mappen en bestandsmetadata,
bewaart de index lokaal en onthoudt de archiefkeuzes. Tot archiveren expliciet
is ingeschakeld, blijven deze keuzes een planning.

De boom toont altijd de werkmap. Archiefmappen worden op hetzelfde relatieve pad samengevoegd. Het vinkje **Verberg gearchiveerde folders** staat aanvankelijk uit. De app bewaart de gekozen zichtbaarheid voor de volgende start. De kolommen tonen **Totaal**, **Lokaal**, **SSD** en **Archief**. Totaal neemt per relatief bestandspad de actieve werkversie, anders de SSD-kopie, anders de archiefversie. SSD omvat zowel de actieve kopie als het archief. Lokaal telt de actieve werkmap, ook wanneer deze via een symlink naar de SSD wijst. Offline gebruikt de app de laatst bekende SSD-index. Boven de boom blijft de geplande omvang na het archiveren en terugzetten zichtbaar.
Een gemengd vinkje toont dat submappen zijn geselecteerd. Uitklappen toont
alle directe submappen. De samenvatting meldt wanneer minder dan 600 GB
actieve data overblijft. Bij een onvolledige scan blijft de doelstatus
onbepaald. De bestaande map `archief` wordt vooraf door Robbert hernoemd
naar `archief1`.

Een mapnaam selecteren toont de bestanden rechts. Dubbelklikken opent een
afbeelding intern, of een ander bestand met de standaardapp. De interne
viewer heeft zoom en een terugknop.

### Archiveren op de SSD

In **Instellingen** kiest Robbert de hoofdmap van de SSD.
De volume-UUID is de identiteit. Start het achtergrondproces en schakel
archiveren in. **Archiveer selectie** voert daarna de gemarkeerde mappen uit,
na bevestiging met het verzoek de betrokken projecten te sluiten.

De bestemming is `archief/<oorspronkelijk relatief pad>` op hetzelfde volume.
Een hele vrije subboom verhuist met een rename. Als een bovenliggende
archiefmap al bestaat door eerder gearchiveerde submappen, worden de
directorycontainers samengevoegd met afzonderlijke rename-acties.
Afwijkende bestanden met hetzelfde pad stoppen de bewerking en blijven
behouden. De uitvoering wordt per map gejournaliseerd en is hervatbaar.

Andere projecten kunnen tijdens het archiveren op de SSD in gebruik blijven.
Het project dat wordt verplaatst moet gesloten zijn vanwege gewijzigde
paden en gekoppelde media. Controle van Adobe-projectafhankelijkheden
blijft een gebruikerscontrole.

### Overgang naar lokaal werken

Deze actie staat apart van archiveren en wordt expliciet bevestigd.
Er moet minder dan 600 GB werkdata zijn en voldoende vrije interne ruimte,
inclusief een marge van 5 procent met een minimum van 1 GB.

1. Kopieer actieve SSD-data naar een tijdelijke map naast `~/data`.
   Sla de map `archief` en bekende volume-beheermappen over.
2. Vergelijk bestandsinhoud met SHA-256, inclusief resourceforks. Controleer
   dat de SSD-bron gedurende de verificatie gelijk bleef.
3. Maak `~/externeSSD` als symbolische link naar het werkelijke macOS-mountpunt.
4. Vervang de bestaande `~/data`-symlink door de gecontroleerde lokale map.
5. Leg de fase **lokaal werken** vast.

De app voert de overgang alleen uit als de oorspronkelijke `~/data` nog
een symlink naar de gekozen SSD-hoofdmap is. Een direct op `~/data`
gemount volume vraagt eerst een passende aanpassing van de mount-inrichting.
De app mount of formatteert zelf geen volumes.

De kopieerfase is hervatbaar. Als de SSD na een onderbreking gewijzigd is,
wordt de tijdelijke kopie opnieuw bijgewerkt vóór omschakelen. Sluit
projecten tijdens de migratie. De SSD behoudt de actieve bronbestanden.

## Lokaal werken en synchroniseren

De lokale `~/data` is de bron voor nieuwe bestanden en wijzigingen.
De actieve kopie op de SSD gebruikt dezelfde relatieve paden, naast de
gereserveerde map `archief`.

Het aparte gebruikersproces start na registratie bij inloggen en blijft
actief als het venster gesloten wordt. Het herkent de SSD aan haar UUID,
opent het venster bij aansluiten en werkt zo nodig de `~/externeSSD`-link bij.

- Tijdens lokaal werken de werkmap en actieve SSD-boom eens per 1, 5, 15, 30 of 60 minuten scannen (standaard 1 minuut). Ongewijzigde bestanden hergebruiken hun opgeslagen inhoudscontrole.
- **Synchroniseer na de scan** gebruikt de verschillen van de voltooide scan als kopieeropdracht. Dit geldt voor de geplande scan en **Scan mappen**. Zonder automatische sync blijft **Synchroniseer nu** beschikbaar. Die handmatige opdracht maakt een actuele vergelijking. Bij herstart of een andere SSD vervalt een voorbereide vergelijking.
- Tijdens het kopiëren bron en bestemming controleren op wijzigingen. Na uitvoering alleen de betrokken SSD-mappen bijwerken in de index.
- Bij aansluiten en herstart direct controleren.
- Bestanden alleen naar de ingestelde, beschikbare SSD schrijven.
- Zonder SSD de achterstand schatten met haar laatste opgeslagen index.
- De archiefmap elke 6, 12, 24 of 48 uur actualiseren (standaard 24 uur). Tijdens de eerste fase geldt dit interval voor de hele SSD.
- Per gewijzigde file eerst naar een tijdelijke doelfile kopiëren, inhoud
  controleren en vervolgens atomair publiceren.
- Gewone lokale verwijderingen doorvoeren als afwezigheid in de werkmap.
  De bestaande SSD-file blijft bewaard. Alleen de expliciete archiefactie
  ruimt een gecontroleerde lokale kopie op.

De achterstand telt gewijzigde onderdelen en hun gehele bestandsgrootte.
Het is een schatting van kopieerwerk. Niet-gewijzigde files worden op basis
van grootte, wijzigingstijd en bestandstype herkend. De kopieercontrole
gebruikt inhoudshashes.

## Archiveren tijdens lokaal werken

1. Sluit het betrokken project.
2. Werk de actieve SSD-map bij en controleer de lokale inhoud tegen de SSD.
3. Verplaats de SSD-map naar `archief`.
4. Controleer de lokale kopie opnieuw. Verplaats haar eerst naar een
   tijdelijke opruimlocatie op de interne schijf.
5. Vergelijk die kopie opnieuw met de geverifieerde archiefinhoud en ruim
   haar dan op. Bij een wijziging blijft de interne data behouden.
6. Verwijder de afgehandelde archiefkeuzes uit de planning.

Eerdere SSD-files die al uit de lokale map verdwenen waren blijven ook in
het archief behouden. De controle bewijst dat alle actuele lokale files
in het archief aanwezig zijn.

## Herstellen

Herstellen verplaatst geselecteerde archiefmappen naar hun actieve SSD-pad.
Tijdens lokaal werken wordt de archiefinhoud eerst in een tijdelijke
lokale map voorbereid en gecontroleerd. Vervolgens wordt zij op het
oorspronkelijke werkpad gepubliceerd.

Gemeenschappelijke bovenliggende mappen mogen al bestaan. Andere actieve
projecten in die mappen blijven behouden. Afwijkende files op hetzelfde
doelpad geven een conflict. Reeds actieve lokale subprojecten worden bij
herstel van een oudermap behouden. Na herstel worden de archiefvinkjes
voor die mappen verwijderd.

## Status, sessies en herstel na fouten

Het mappenscherm kan de archiefinhoud in de werkmapboom tonen of verbergen. De
lijst gebruikt opgeslagen indices. **Scan mappen** vraagt een
actuele scan aan. Het statusscherm toont de lopende fase, voortgang,
achterstand en laatste geslaagde synchronisatie.

Ook offline toont het mappenscherm de opgeslagen inhoud en bestandsnamen.
Selecties voor archiveren en terugzetten blijven elk apart bewaard.
Een bevestigde opdracht blijft in de lokale wachtrij tot de juiste SSD is
gekoppeld. Onder **Activiteit** zijn de geplande opdrachten te zien.

Tijdens lokaal werken houdt de worker de laatste geslaagde sync bij.
Een volledige vergelijking die nul achterstand vindt op de juiste SSD telt
mee. Zonder eerdere sync geldt het begin van de bewaking als uitgangspunt.
Vanaf zeven dagen toont de app een waarschuwing en stuurt de worker maximaal
eenmaal per 24 uur een macOS-melding, met toestemming voor meldingen.

De aparte testomgeving gebruikt dezelfde worker en bestandsbewerkingen met
een SSD-map, eigen index, instellingen en wachtrij. Loskoppelen maakt het
gesimuleerde mountpad onbereikbaar. De ruimtegrens is in deze omgeving
600 kB voor de voorbeeldbestanden en 600 GB voor eigen testmappen. Bij eigen mappen bepaalt het werkpad de beginfase. Een symlink naar de SSD start de SSD-fase en wordt bij migratie vervangen door de geverifieerde lokale werkmap. Twee afzonderlijke mappen starten in de lokale fase. De SSD-map en werkmap worden aan hun mapidentiteit herkend. Automatisch kopiëren staat aanvankelijk uit. Begin opnieuw verwijdert uitsluitend de gemarkeerde oefenomgeving.

**Activiteit** toont recente uitvoeringen en hun log. Opdrachten, sessies,
journalen en status staan in
`~/Library/Application Support/WerkmapBackup/`.

Er loopt maximaal één uitvoerende worker en één bestandsbewerking tegelijk.
Een opdracht legt vast voor welke SSD en werkmap zij bedoeld is.
Instellingen kunnen tijdens uitvoering niet worden gewijzigd.
Archief- en migratiefouten bewaren hun opdracht voor **Probeer opnieuw**.
Automatisch synchroniseren wacht op afhandeling van zulke fouten.
Tijdelijke synchronisatiefouten worden bij een volgende controle geprobeerd.

## Backblaze, Time Machine en Syncthing

Backblaze en Time Machine verzorgen de versiegeschiedenis. De app heeft
hiervoor nog geen betrouwbare statuskoppeling. Syncthing blijft afzonderlijk
de actieve werkdata met Robberts Mac delen. De app wijzigt zijn configuratie
niet. De oude ruimtewens van 500 GB op Robberts Mac is een afzonderlijke
grens; de huidige archiefselectie gebruikt expliciet minder dan 600 GB.

Vóór werkelijk migreren moeten dekking van de nieuwe lokale en SSD-paden
in beide back-updiensten, Syncthing en gekoppelde Adobe-bestanden worden
gecontroleerd. De laatste bekende controle op Karens Mac meldde ongeveer
257 GB interne vrije ruimte. De migratie gebruikt altijd de actuele meting.

## Bestandsvergelijking en weergave (0.13.0)

**Scan mappen** vergelijkt per locatie namen, grootte en tijdstempels met de vorige scan. Een blauwe stip markeert ook bovenliggende mappen. Bij **Gelijk** verdwijnt de stip direct. Bij lokaal werken bewaart de index bovendien een SHA-256 van beide bestandsforks. De scan hergebruikt deze inhoudscontrole bij dezelfde bestandsidentiteit, grootte, wijzigingstijd en macOS-metadatatijd. Oude indices blijven leesbaar. De eerstvolgende scan vult de ontbrekende informatie aan.

Tijdens lokaal werken toont de boom per map **Gelijk**, **Verschilt**, **Alleen lokaal** of **Onbekend**. Gelijk vereist overeenkomende paden, bestandstypen, inhoud, linkdoelen en aanmaak- en wijzigingstijden binnen de vergeleken mappen. Offline staat de vergelijkingstijd van de opgeslagen gegevens erbij. In de eerste fase toont **Lokaal** de werkmap via de symlink. Totaal telt dezelfde bestanden eenmaal.

Kopiëren neemt op APFS aanmaak-, wijzigings- en toegangstijden over, ook voor mappen en symbolische links. Maptijden worden na hun bestanden gezet. macOS beheert de inode-wijzigingstijd (ctime) zelf. Lezen kan de toegangstijd later weer wijzigen. Bij een fout bij het instellen van de tijden meldt de bewerking dit.

De gedeeltelijke vinkjes en de omvang van de archiefselectie komen bij openen uit dezelfde bewaarde keuzes en mapindex. Het instellingenvenster toont werkplek, meldingen en testbediening zonder scrollen.

## Validatie

`macos/test.sh` gebruikt uitsluitend tijdelijke mappen. Het controleert
archiveren, herstellen, lokale migratie, synchronisatie, behoud van
SSD-files bij lokale verwijdering, lege mappen, hervatten na onderbreking,
verouderde migratiekopieën en geneste archief/herstelacties.

Voor 0.14.2 is de native interface getest met een afzonderlijke werkmap en
een gemount APFS-schijfbestand. De proef omvatte annuleren, gemengde selecties
na heropenen, verplaatsen op de SSD, migreren, offline herstellen via de
wachtrij, handmatige en automatische sync, en archiveren van een nieuw project.
Bij een volle SSD bleven de oude doelversie en de lokale bron behouden. De
kopie slaagde na vrijmaken van ruimte. Een verborgen projectmap met een naam
als `.TemporaryItems` gaat mee bij kopiëren, controleren en herstellen.
Bij normale start zonder worker is een bestaande selectie gecontroleerd
met een index van 26.000 bestanden.

Registratie van de nieuwe LaunchAgent en de volledige UX zijn nog niet
op Karens Mac beproefd. De lokale ontwikkelversie wordt pas na een
afzonderlijke opdracht daar geïnstalleerd.
