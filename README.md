# Zenith

**Stato:** Beta · fa parte di [Selfmade Utilities](https://github.com/bennhouse)

Pianificatore per la fotografia di paesaggio e di astrofotografia. macOS 15+, SwiftUI, nessuna dipendenza esterna.

![Pianifica](docs/1-pianifica.png)

| Cielo | Foto del cielo profondo |
|---|---|
| ![Cielo](docs/2-cielo.png) | ![Andromeda](docs/3-andromeda.png) |

| Oggetti | Luoghi |
|---|---|
| ![Oggetti](docs/4-oggetti.png) | ![Luoghi](docs/5-luoghi.png) |

- **Pianifica**: le prossime sette notti (fase lunare, buio senza Luna, cielo previsto da ilMeteo, indice), la giornata da mezzogiorno a mezzogiorno con le fasi della luce, l'altezza di Sole, Luna e nucleo della Via Lattea, il meteo ora per ora di ilMeteo e le nubi per strati di Open-Meteo, gli eventi con gli azimut, le finestre per fotografare (ore d'oro e blu, notte astronomica, buio senza Luna, nucleo), la Luna con le prossime fasi, le direzioni di alba, tramonto e Luna su una mappa, gli oggetti migliori della notte.
- **Cielo**: vista del cielo in proiezione stereografica, come Stellarium: stelle con colore e luminosità, costellazioni con i nomi italiani, oggetti del cielo profondo, pianeti, Sole, Luna con la sua fase, Via Lattea, griglie, colore del cielo dal crepuscolo al giorno, inquadratura della fotocamera. Trascina per girarti, rotella o pinch per lo zoom, clic su un oggetto per i dettagli, barra del tempo per spostare l'ora.
- **Oggetti**: cerca un oggetto (Andromeda, M42, Giove, Vega, Orione…) e vedi dove guardare nella notte (bussola del cielo con il tratto visibile nel buio), quando sorge, culmina e tramonta, se è visibile di notte, la distanza dalla Luna, l'esposizione massima (NPF) con la tua attrezzatura e le notti migliori dei prossimi 12 mesi.
- **Luoghi**: luoghi salvati con altitudine, fuso orario, comune di ilMeteo e luminosità del cielo. La mappa mostra a richiesta l'inquinamento luminoso, con il valore sotto il puntatore; doppio clic per spostare il punto.

## Da dove vengono i dati

- **Meteo**: ilMeteo (www.ilmeteo.it), dalla pagina oraria pubblica del comune scelto: cielo, temperatura, precipitazioni, vento, umidità, visibilità. Zenith la legge, non la modifica, e tiene il link alla pagina. Si aggiorna ogni 45 minuti o con ⌘R.
- **Nubi per strati, punto di rugiada, altitudine**: Open-Meteo (open-meteo.com), gratuito e senza chiave; si può spegnere nelle impostazioni.
- **Calcolato da Zenith**: posizioni di Sole, Luna e pianeti, alba e tramonto, crepuscoli, ore d'oro e blu, fasi lunari, visibilità degli oggetti (algoritmi di Jean Meeus, *Astronomical Algorithms*; elementi planetari di E. M. Standish, JPL). Verificati con Skyfield e l'effemeride JPL DE421: posizioni entro 0,07°, eventi entro 10 s (`zenith-cli selftest`).
- **Stelle**: catalogo HYG v4.1 (David Nash, astronexus.com), CC BY-SA 4.0. Fino alla magnitudine 7,5 circa.
- **Cielo profondo**: OpenNGC (Mattia Verga), CC BY-SA 4.0. Tutti i 110 oggetti di Messier e gli NGC/IC più luminosi.
- **Linee delle costellazioni**: Stellarium, cultura "modern" (GPL v2+). Da Stellarium vengono anche le idee per la rifrazione (Saemundsson) e la resa delle stelle; il codice è scritto da zero.
- **Inquinamento luminoso**: Light Pollution Atlas 2025 di David Lorenz (djlorenz.github.io/astronomy/lp), calcolato dalle luci notturne VIIRS dell'Earth Observation Group (Colorado School of Mines). È la luminosità artificiale del cielo allo zenit, modellata: Zenith la mostra in mag/arcsec² e nelle zone dell'atlante, non come scala di Bortle, come chiede l'autore. Inclusa nell'app per Europa e Mediterraneo (15°O-45°E, 35°N-75°N, 6 MB), funziona senza rete; si rigenera con `scripts/make-lightpollution.py`. L'atlante non ha una licenza esplicita: uso personale, con citazione.
- **Foto del cielo profondo**: ritagli a colori della Digitized Sky Survey (DSS2: STScI, Palomar, UK Schmidt) dal servizio hips2fits del CDS di Strasburgo, per i 110 oggetti di Messier e una quarantina di nebulose e galassie NGC/IC. Nella vista Cielo compaiono in dissolvenza quando si avvicina lo zoom, in scala e orientate. Incluse nell'app; si rigenerano con `scripts/fetch-dso-images.py` e `scripts/process-dso-images.swift`. Uso non commerciale, con citazione.
- **Attrezzatura**: la libreria di Darkroom, in sola lettura.

Il codice di Zenith è distribuito con licenza MIT (`LICENSE`). I file in `Resources/Data` derivati da HYG e OpenNGC sono distribuiti con la stessa licenza CC BY-SA 4.0; gli altri dati mantengono le condizioni indicate sopra.

## Sviluppo

    swift build --product zenith-cli && .build/debug/zenith-cli selftest   # verifica il motore astronomico
    .build/debug/zenith-cli night 45.46 9.19 andromeda                      # una notte da terminale
    scripts/build-app.sh                                                     # compila, firma e installa in /Applicazioni

- `scripts/make-data.py` rigenera i cataloghi da HYG, OpenNGC e Stellarium.
- `scripts/make-reference.py` rigenera i valori di riferimento dei test (Skyfield + DE421).
- Sviluppo dell'interfaccia: `ZENITH_SNAPSHOT=<cartella>` salva una PNG della finestra ogni secondo; `ZENITH_STATE_DIR` usa una cartella dati separata; `ZENITH_FIXTURES=Tests/Fixtures` usa pagine ilMeteo salvate invece della rete. `ZENITH_MAPLOG=1` stampa posizione e zoom della mappa dei Luoghi a ogni spostamento. `ZENITH_SKYLOG=1` stampa direzione e campo della vista Cielo a ogni fotogramma di una planata o di uno zoom. `ZENITH_LIGHTMAP=1` accende l'overlay dell'inquinamento luminoso; `ZENITH_LPTILES=<cartella>` salva alcune tessere dell'overlay come PNG ed esce. `ZENITH_PLACE="lat,lon,nome[,quota];…"` crea luoghi in una cartella dati vuota; `ZENITH_NOGEAR=1` non legge l'attrezzatura di Darkroom (gli screenshot qui sopra usano entrambi). `ZENITH_SCROLL=<punti>` fa scorrere la pagina per catturare ciò che sta sotto. `ZENITH_BENCH=1 ZENITH_SECTION=sky` misura la fluidità della vista Cielo (fotogrammi al secondo mentre gira e scorre il tempo). Vedi `DevHooks` in `App.swift`.

Prestazioni misurate (finestra 1320×880, Retina): la vista Cielo resta a 60 fps girando e scorrendo il tempo, e un fotogramma costa da 1 a 5 ms. A riposo l'app usa lo 0% di CPU e circa 120 MB di memoria.

Dati salvati in `~/Library/Application Support/Zenith/state.json`.
