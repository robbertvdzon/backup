# Back-up en archivering van Karens Mac

Bijgewerkt op 29 november 2026.

## Huidige bouwfase

De app is voorlopig uitsluitend bedoeld om vanuit de SSD via `~/data`
archiefkandidaten te registreren. De actuele frontend heeft een overzicht
voor SSD/Backblaze/Syncthing en een archiefselectie. De overzichtsdiensten
hebben nog geen echte Backblaze- of Syncthing-koppeling.

De selectie bewaart een lokale scan en een lokaal keuzebestand. Per map
zijn totaal, geselecteerd archief en resterende werkdata zichtbaar.
Gedeeltelijke selectie verschijnt als een grijs gemengd vinkje. Uitklappen
toont alle submappen. De app meldt of minder dan 600 GB werkdata overblijft.
Een onvolledige scan krijgt geen geslaagde doelstatus.

De app bevat geen uitvoerend back-upproces. Bij het upgraden wordt de oude
agent gestopt en afgemeld. Kopiëren, archiveren, migratie en herstellen
volgen nadat Karen voldoende archiefkandidaten heeft geselecteerd.
De bestaande SSD-map `archief` wordt door Robbert naar `archief1` hernoemd.

De volgende paragrafen bevatten eerdere uitgangspunten voor vervolgstappen.
Ze zijn geen beschrijving van functies die in deze selectieversie actief zijn.

## Inrichting en dagelijks gebruik

1. **Inrichting — SSD-archief als vertrekpunt.** De planner indexeert
   Karens bestaande archief-SSD, die nu via `~/data` bereikbaar is.
   Karen wijst in de boom projecten en subprojecten aan en kiest welke
   mappen straks in de lokale werkmap moeten komen. De app bewaart de
   index en keuzes. De eerste lokale kopie van die selectie is een aparte
   migratiestap van SSD naar werkmap, met behoud van relatieve paden.
2. **Dagelijks gebruik — lokale werkmap als bron.** Na de inrichting
   maakt en bewerkt Karen nieuwe mappen en projecten in de lokale
   werkmap. Bij een aangesloten SSD synchroniseert de app nieuwe en
   gewijzigde werkbestanden vanaf die map naar hetzelfde relatieve pad
   in het SSD-archief. Als een bestand of project uit de werkmap verdwijnt,
   blijft de archiefkopie op de SSD staan. Een gearchiveerd project opnieuw
   actief maken is een bewuste actie van archief naar werkmap.

De beoogde paden na de migratie zijn een echte lokale map `~/data` voor
het dagelijkse werk en `~/archief` als toegang tot de SSD. De bestaande
`~/werkmap` → `/Volumes/data/werkmap-backup`-spiegel hieronder beschrijft
de huidige app en staat los van de beoogde archiefsynchronisatie.

## Bevestigde wensen

- De bestaande map `/Users/karenvleugel/werkmap` is de actieve werkmap. Karen kan
  daarin werken terwijl de externe schijf losgekoppeld is.
- Syncthing synchroniseert die werkmap tussen Karens Mac en Robberts MacBook.
  De map is op beide Macs lokaal beschikbaar.
- Op Karens externe schijf komt een aparte map `werkmap-backup` voor de
  back-up van haar actieve werkmap. Op dezelfde schijf staat ook het archief
  van afgeronde projecten.
- Bij uitval van Karens laptop moet ze snel kunnen doorwerken op Robberts
  MacBook, liefst zonder accountmigratie. Daar is maximaal **500 GB**
  beschikbaar voor deze werkwijze.
- Alle gewenste bestanden moeten via zowel Backblaze als Time Machine
  herstelbaar blijven, ook nadat ze zijn gearchiveerd.

## Huidige situatie

Volgens de controles op Karens Mac draait die op macOS 26.6.2. De externe
SSD `/Volumes/data` gebruikt versleuteld APFS en heeft een capaciteit van
4 TB, waarvan ongeveer 1,36 TB vrij was.

- **Backblaze** stond op continu met één jaar versiegeschiedenis. De interne
  schijf en `data` waren geselecteerd. De interface meldde geen resterende
  bestanden. Er waren standaarduitsluitingen zichtbaar. De dekking van de
  gewenste projectbestanden moet nog worden gecontroleerd.
- **Time Machine** maakte versleutelde back-ups naar
  `sno-timemachine.local`, ieder uur, ook op batterij. Tijdens de controle
  liep er een back-up. De voltooiing en het herstel van bestanden vanaf de
  externe SSD zijn nog niet gecontroleerd.
- **Syncthing** toonde zeven mappen van samen circa 2,21 TiB op Karens Mac:
  `archief`, `documenten`, `email`, `fotos`, `karen`, `lettertypes` en
  `robbert-shared`. Robberts MacBook was verbonden en voor de gedeelde
  bestanden bijgewerkt. De omvang en instellingen van die gedeelde scope
  moeten per map worden vastgesteld.

## Voorgestelde taakverdeling

- Bewaar complete actieve projecten in de werkmap. Beide Macs gebruiken
  dezelfde Syncthing-map voor deze werkbestanden. Tel als voorstel ook
  lokale Syncthing-versies mee voor het bewaken van de grens van 500 GB.
- Gebruik bij uitval de laatste gesynchroniseerde actieve kopie op Robberts
  Mac en de SSD voor het archief. Controleer vooraf of de benodigde apps,
  licenties, fonts en gekoppelde media daar beschikbaar zijn.
- Gebruik Backblaze en Time Machine voor herstel van verloren, beschadigde
  of oudere bestanden. Sluit de SSD lang genoeg aan om nieuwe bestanden te
  laten opnemen. Laat bestaande archiefprojecten zoveel mogelijk op hun
  huidige locatie om onnodige grote dataverplaatsingen te voorkomen.

## Back-up van de werkmap

De bron is de actieve werkmap op Karens interne schijf. De geplande bestemming
is `/Volumes/data/werkmap-backup`. Syncthing synchroniseert de actieve
werkmappen tussen de Macs. De back-upapp schrijft de back-up
rechtstreeks naar de externe schijf.

De back-up is een eenrichtingsspiegel. De agent kopieert nieuwe en gewijzigde
bestanden naar de SSD en verwijdert bestanden uit de spiegel wanneer ze uit
de werkmap zijn verdwenen. Time Machine en Backblaze verzorgen de
versiegeschiedenis. Test het terugzetten van een bestand naar een aparte map.

## macOS-app

De eerste SwiftUI-versie toont de lokale werkmap en de aanwezigheid van de
externe back-upmap. De werkmap toont de totale bestandsgrootte. Het venster
toont de laatste geslaagde SSD-back-up zodra de agent een voltooiing heeft
vastgelegd. Backblaze en Syncthing tonen vooralsnog een onbekende status.

De app bestaat uit twee onderdelen op Karens Mac:

- **Achtergrondproces.** Een macOS LaunchAgent start bij het inloggen en
  bewaakt het ingestelde volume. Zodra het volume is aangekoppeld en
  toegankelijk is, opent de agent het statusvenster en start de agent de
  back-up van de werkmap. Gebruik de volume-UUID om de SSD te herkennen.
  Controleer bij de eerste start ook of de SSD al is aangekoppeld. De agent
  voert maximaal één back-up tegelijk uit, ook bij een handmatig verzoek.
  Zolang de SSD aangesloten is, controleert de agent standaard elk uur op
  wijzigingen. Bij wijzigingen start hij een back-up. Na slaap haalt hij
  een gemiste controle in zodra de Mac wakker en de SSD toegankelijk is.
  Het venster opent bij aansluiten en blijft bij uurcontroles op de
  achtergrond als het gesloten is.
- **SwiftUI-app in Programma’s.** Het venster toont bron, bestemming,
  voortgang, laatst geslaagde back-up en eventuele fouten. Via **Start
  back-up** kan Karen de agent om een handmatige uitvoering vragen. Het
  sluiten van het venster heeft geen invloed op de uitvoering.

De agent bewaart de laatste status zodat het venster die na opnieuw openen
kan tonen. Tijdens een uitvoering toont het venster de voortgang die de
agent meldt. De agent legt het tijdstip van de laatste geslaagde SSD-back-up
pas vast nadat kopiëren en controleren zijn voltooid. Een controle zonder
wijzigingen of een onderbroken back-up verandert dit tijdstip niet.

Als er al een gevulde back-upmap staat bij de eerste spiegeling, bewaart de
agent deze onder een aparte naam naast de spiegel.

## Archiveren

1. Laat de gebruiker een project kiezen en sluiten voordat het kopiëren
   begint. Bepaal welke projectbestanden en externe afhankelijkheden mee
   moeten en controleer de vrije ruimte.
2. Kopieer naar een tijdelijke bestemming op de SSD. Houd bij welke bestanden
   al zijn gekopieerd. Na afkoppelen of herstart controleert de app de bron
   en de SSD opnieuw voordat de gebruiker verdergaat.
3. Vergelijk bron en kopie op volledigheid en inhoud. Wijzigingen aan de bron
   tijdens het kopiëren leiden tot een nieuwe controle. Maak de definitieve
   archiefmap pas beschikbaar nadat de controle is geslaagd.
4. Open een representatief project vanaf de SSD en controleer of het zijn
   media en andere afhankelijkheden kan vinden.
5. Controleer of de archiefkopie terug te zetten is via Backblaze en Time
   Machine. Zet voor de proef terug naar een aparte map en controleer de
   teruggezette bestanden. Een lege wachtrij of een algemene
   voltooiingsmelding bewijst op zichzelf geen dekking van dit project.
6. Controleer wat opruimen via Syncthing doet op beide Macs. Een verwijdering
   in de gesynchroniseerde werkmap kan doorwerken op Robberts Mac. Opruimen
   gebeurt pas na een aparte keuze. Als de opslaglimiet is bereikt, meldt de
   app dit zodat de gebruiker kan kiezen wat actief moet blijven.

## Eerste proef en open punten

- Kies één representatief Adobe-project en leg vast welke gekoppelde media,
  assets en overige afhankelijkheden nodig zijn. Laat de bron staan
  gedurende de proef.
- Meet of het archiveren leidt tot herupload of hergebruik van bestaande
  data bij Backblaze, Time Machine en Syncthing. Gebruik de uitkomst om de
  aanpak voor grotere projecten te bepalen. Ga pas daarna over tot grote
  verplaatsingen.
- Stel per Syncthing-map het pad, de gedeelde apparaten, maprichting,
  negeerregels en versie-instellingen vast. Meet daarna het actuele gebruik
  op Robberts Mac, inclusief versies, ten opzichte van de limiet van 500 GB.
- Karens werkmap valt volgens de gecontroleerde Syncthing-configuratie niet
  onder een bestaande gedeelde map. Kies het pad op Robberts Mac en leg de
  gezamenlijke map-ID vast. Op zijn Mac is nu alleen
  `~/data-robbert/documenten` als Syncthing-map ingesteld.
- Leg vast hoe de app per project betrouwbare dekking kan tonen en welke
  controles door de gebruiker moeten worden bevestigd.
- Test afkoppelen en hervatten tijdens een kleine kopieerproef voordat de
  app voor grotere archiveringen wordt gebruikt. Leg ook het gedrag bij
  bestaande doelmappen en te weinig vrije ruimte vast.
