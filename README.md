<img src="logo/logo.png" width="160" alt="Logo di NotchVivo: un MacBook con due occhi nel notch">

# NotchVivo

Un'app per Mac che rende vivo il notch: musica, timer, batteria, calendario e altro, senza occupare spazio.

## Cosa fa

- **Spotify:** copertina e 5 puntini che si muovono con l'audio vero. Passando sul notch: comandi, barra trascinabile, testo sincronizzato e Mi piace.
- **Timer:** tempi rapidi o scritti a mano, con il bordo del notch che si consuma.
- **Ultime copie:** le ultime 3 cose copiate, a portata di clic.
- **File nel notch:** trascini un file sul notch e lo riprendi quando ti serve; l'originale resta dov'è.
- **Batteria:** un'onda lungo il bordo quando colleghi il caricatore, anche a Mac bloccato, e un impulso al 20%, al 10% e a carica completa.
- **Avvisi:** eventi del calendario, download di Safari e Chrome, webcam e microfono in uso.
- **Accensione:** il buio dello schermo viene aspirato nel notch.
- **Aggiornamenti:** quando esce una versione nuova il notch ti avvisa, e la installi con un clic.

Ogni funzione si accende e si spegne da ✨ → **Personalizza**.

## Cosa serve

- macOS 14.2 o successivo, su MacBook Air (M2 o successivi) o MacBook Pro 14"/16" (2021 o successivi) con il notch. Provata su MacBook Air M4.
- solo per creare il DMG da sé: gli strumenti da riga di comando di Apple (`xcode-select --install`)

## Installazione

1. Scarica `NotchVivo-<versione>.dmg` dalla pagina [Releases](https://github.com/IlBeps/NotchVivo/releases/latest) e aprilo.
2. Trascina **NotchVivo** su **Applications**, poi espelli il disco.
3. Apri NotchVivo da Applicazioni. La prima volta macOS la blocca, perché l'app non è firmata con un certificato Apple a pagamento: chiudi l'avviso senza spostarla nel Cestino.
4. Vai in **Impostazioni di Sistema → Privacy e sicurezza**, scorri fino a "Sicurezza" e clicca **Apri comunque** accanto a NotchVivo. Conferma con la password o Touch ID.

Il passaggio 4 può servire di nuovo se aggiorni scaricando il DMG a mano. Fallo solo se il DMG arriva dalla pagina Releases di questo progetto.

### Aggiornarla

Dalla versione 1.5 NotchVivo cerca gli aggiornamenti all'avvio e una volta al giorno. Quando ne trova uno il notch si apre: clicca l'avviso e l'app si scarica, si sostituisce e si riapre da sola. Puoi cercarli anche da ✨ → **Controlla aggiornamenti…**, o spegnere il controllo automatico da **Personalizza**.

Dalle versioni precedenti, o se l'aggiornamento non riesce: ✨ → **Esci da NotchVivo**, poi ripeti i passaggi dell'installazione e scegli **Sostituisci**. Se un permesso risulta attivo ma non funziona, esci dall'app, azzera i permessi con questo comando e riaprila:

```
tccutil reset All it.notchvivo.app
```

### Creare il DMG da sé

```
git clone https://github.com/IlBeps/NotchVivo.git
zsh NotchVivo/crea-dmg.sh
```

Lo script compila l'app per Mac Apple e Intel e crea `NotchVivo-<versione>.dmg` nella cartella del progetto, senza installare nulla. Sui Mac Intel non è mai stata provata.

### Rimuoverla

✨ → **Esci da NotchVivo**, poi cestina `NotchVivo.app` da `/Applications` e la cartella `~/Library/Application Support/NotchVivo`.

## Permessi

macOS li chiede al primo uso, e di nuovo dopo ogni aggiornamento.

| Permesso | A cosa serve |
| --- | --- |
| Controllare Spotify | leggere il brano e usare i comandi |
| Registrare l'audio di sistema | muovere i puntini; ascolta solo Spotify e non salva nulla |
| Calendario | aprire il notch quando scatta un avviso |

## Mi piace

Serve Spotify Premium. Ognuno crea la propria app gratuita su [developer.spotify.com](https://developer.spotify.com/dashboard): al primo clic sul cuore compaiono i passaggi.

## Privacy

- Nessuna statistica e nessun server dell'app.
- Per cercare gli aggiornamenti chiede a GitHub qual è l'ultima versione, senza inviare dati tuoi. Si può spegnere.
- Le copie restano solo in memoria e spariscono alla chiusura.
- Con il testo acceso, titolo e artista vengono inviati a [LRCLIB](https://lrclib.net).
- Le copertine arrivano da Spotify.
- L'accesso ai Mi piace è salvato in `~/Library/Application Support/NotchVivo`, leggibile solo dal tuo utente.

## Limiti

- Per disegnare sopra la schermata di blocco usa funzioni private di macOS (SkyLight): un aggiornamento potrebbe disattivare quella parte, e l'app non può stare sull'App Store.
- I download di Firefox potrebbero non comparire.

## Crediti

- Testi: [LRCLIB](https://lrclib.net)
- L'idea per la finestra sopra il blocco viene da [SkyLightWindow](https://github.com/Lakr233/SkyLightWindow)

## Licenza

[MIT](LICENSE): puoi usare, modificare e ridistribuire il codice, mantenendo la nota di copyright.

Progetto indipendente, non affiliato a Spotify o Apple.
