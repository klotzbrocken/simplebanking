#!/usr/bin/python3
"""Datenwächter: Prüft, dass nur Beispieldaten in dieses Repository kommen.

Läuft als Git-Hook vor jedem Commit und jedem Push und hält beides an, wenn etwas nach einer echten Buchung aussieht.

1. Formatregeln (überall gleich): Kontonummern, Kartenbelege, Kaufzeiten, Händlerorte, Gläubiger-IDs. Erlaubt sind nur
   erfundene Werte: eine Ziffernfolge wie 123456, ein Wort mit Muster, Beispiel, Test oder Demo, oder ein Eintrag in
   datenwaechter-erlaubt.txt.
2. Abgleich mit der App-Datenbank auf diesem Mac, nur lesend: Nummern, Wortlaut, Namen, Datum mit Betrag und Händler.

Die Ausgabe nennt Datei, Zeile und Regel, nie den Inhalt. Im Zweifel wird angehalten.

  --einrichten   Hooks in diesem Klon anlegen oder erneuern
  --index        vorgemerkte Änderungen (pre-commit)
  --nachricht F  Commit-Text (commit-msg)
  --push         alles, was hochgeladen würde (pre-push)
  --alles        ganzer Stand, nur Formatregeln
  --text         Text von der Standardeingabe, etwa für Release-Notizen
  --befehl       Claude-Code-Hook: prüft gh-Texte, verbietet das Umgehen der Hooks
  --selbsttest   prüft die Regeln an erfundenen Beispielen
"""
import collections, csv, functools, hashlib, io, json, os, re, shutil, sqlite3, subprocess, sys, urllib.parse

HIER = os.path.dirname(os.path.abspath(__file__))
DATENBANK = os.path.expanduser("~/Library/Application Support/simplebanking/transactions.db")


def git(*a, eingabe=None):
    return subprocess.run(["git", "-c", "core.quotePath=false", *a], input=eingabe, stdout=subprocess.PIPE,
                          check=True).stdout.decode("utf-8", "replace")


def ordner():
    return os.path.join(os.path.abspath(git("rev-parse", "--git-common-dir").strip()), "datenwaechter")


def liste(name):
    """Eine Datei aus dem lokalen Ordner im Git-Verzeichnis. Sie wird nie eingecheckt."""
    p = os.path.join(ordner(), name)
    if not os.path.exists(p):
        return []
    with open(p, encoding="utf-8") as f:
        return [z.split("#")[0].strip() for z in f if z.split("#")[0].strip()]


def kurz(s):
    return hashlib.sha256(s.strip().lower().encode("utf-8", "replace")).hexdigest()[:16]


# MARK: - 1. Formatregeln

def erlaubt_datei():
    return next(p for p in (os.path.join(HIER, "datenwaechter-erlaubt.txt"), os.path.join(HIER, "erlaubt.txt")) if os.path.exists(p))


with open(erlaubt_datei(), encoding="utf-8") as f:
    _eintraege = [z.split("#")[0].strip() for z in f]
BILDORDNER = tuple(z[7:].strip() for z in _eintraege if z.startswith("ordner:"))
BILDER = {z[5:].strip() for z in _eintraege if z.startswith("bild:")}
norm = lambda s: re.sub(r"\s+", " ", s).strip().upper()
WERTE = {norm(z) for z in _eintraege if z and not z.startswith(("ordner:", "bild:"))}

ERFUNDEN = re.compile(r"(?i)muster|beispiel|test|demo|example|laden/adresse")
_REIHEN = ["0123456789012345", "9876543210987654"]
_lauf = lambda n: re.compile("|".join(sorted({r[i:i + n] for r in _REIHEN for i in range(16 - n + 1)})))
LAUF5, LAUF6 = _lauf(5), _lauf(6)

LAENGE = dict(AT=20, BE=16, CH=21, CZ=24, DE=22, DK=18, EE=20, ES=24, FI=18, FR=27, GB=22, HU=28, IE=22, IT=27, LI=21, LT=20,
              LU=20, LV=21, MT=31, NL=18, NO=15, PL=28, PT=25, RO=24, SE=24, SI=19, SK=24)
IBAN = re.compile(r"(?<![A-Za-z0-9+/=])[A-Za-z]{2}\d{2}(?: ?[0-9A-Za-z]){11,40}")


def ibans(zeile):
    """Alle gültigen Kontonummern der Zeile, auch mit angehängtem Text dahinter."""
    for m in IBAN.finditer(zeile):
        k = m.group(0).replace(" ", "").upper()
        n = LAENGE.get(k[:2])
        if n and len(k) >= n and int("".join(str(int(c, 36)) for c in k[4:n] + k[:4])) % 97 == 1:
            yield k[:n]


REGELN = [
    ("Kartenbeleg", re.compile(r"\b(?:MC|FE|VI|VISA)/\d{6,}")),
    ("Kartenzahlung mit Ablaufdatum", re.compile(r"\bDebitk\.?\s?\d*\s+\d{4}-\d\d")),
    ("PayPal-Nummer", re.compile(r"\bPP\.\d{3,6}\.PP|(?<=PayPal )\d{12,13}\b|\b1\d{12}(?=/?\s*PP\.)")),
    ("Kassenbeleg", re.compile(r"\b(?:Gir|ELV)\s?\d{8}\b")),
    ("Kaufzeit", re.compile(r"(?<![\d.])[0-3]\d\.[01]\d\.?(?:20\d\d)? [0-2]\d[:.][0-5]\d(?![\d.])|\b20\d\d-\d\d-\d\dT\d\d[:.]\d\d(?=\s+Debitk)")),
    ("Händlerort", re.compile(r"(?<=[\wÄÖÜäöüß.])//[A-Za-zÄÖÜäöüß][A-Za-zÄÖÜäöüß .\-]{1,30}/[A-Z]{2}\b|(?<=\d)\\{1,4}[A-ZÄÖÜ][A-Za-zÄÖÜäöüß]{3,}")),
    ("Kartentext", re.compile(r"\bCRV[.*][^/\n\"]{2,40}/[^\"\n]{2,60}")),
    ("Gläubiger-ID", re.compile(r"\b[A-Z]{2}\d\dZZZ[0-9A-Z]{8,28}|\bDE\d\d[A-Z0-9]{3}0\d{10}\b")),
]
DATEN = re.compile(r"(?i)\.(csv|tsv|db|sqlite3?|xlsx?|numbers|mt940|sta|camt\w*|ofx|qif|pdf|eml|mbox|msg|har|jsonl)$")
BILD = re.compile(r"(?i)\.(png|jpe?g|heic|webp|gif|tiff?|mov|mp4)$")
KONTOAUSZUG = re.compile(r"urn:iso:std:iso:20022:tech:xsd:camt|^:(?:20|25|60F|61|86):")
PROGRAMM = re.compile(r"\.(swift|py|tsx?|md|sh)$")
UEBERSPRINGEN = re.compile(r"(?i)\.(svg|pbxproj|resolved|lock)$|package-lock\.json$|yaxi-bank-catalog\.json$|GeneratedBankColors|\.build/")


def formatfunde(zeile):
    if any(norm(i) not in WERTE and not LAUF6.search(i) for i in ibans(zeile)):
        yield "Kontonummer"
    for name, r in REGELN:
        for m in r.finditer(zeile):
            w = m.group(0)
            if norm(w) not in WERTE and not ERFUNDEN.search(w) and not LAUF5.search(w):
                yield name
                break


def dateifund(pfad, blob):
    """Datendateien und Bilder: Ein Bildschirmfoto kann einen Kontoauszug zeigen, darum einzeln freigeben."""
    if blob in BILDER or UEBERSPRINGEN.search(pfad):
        return None
    if DATEN.search(pfad):
        return "Datendatei"
    if BILD.search(pfad) and not pfad.startswith(BILDORDNER) and ".xcassets/" not in pfad:
        return "Bild, noch nicht freigegeben"
    return None


# MARK: - 2. Abgleich mit den eigenen Buchungen

ALLGEMEIN = set("""gmbh und der die das von für fuer mit bei bank zahlung ihr ihre einkauf karte umsatz datum betrag rechnung lastschrift
gutschrift überweisung ueberweisung dauerauftrag kartenzahlung folgelastschrift basislastschrift zahl system debitmastercard berlin
deutschland germany kundennummer vertrag nummer kreditkarte online shop store markt konto danke dankt sagt europe luxembourg sarl paypal cie
visa mastercard debitk folge erst sepa eref mref cred svwz abwa monat jahr miete gehalt lohn strom beitrag abschlag wwww https http com www
nicht test eine einen ist sind wird aus auf per den dem des nach über kein keine oder als auch noch nur wenn wie dass date name description
account amount euro zinsen entgelt gebühr sparen sparrate iban muster beispiel mustermann musterfrau""".split())
FORMAT = set("""swift gvc iso ddt sto trf chg msc pmnt rddt bbdd oder zahl system debitmastercard umsatz gebucht eur folgelastschrift
basislastschrift sepa kartenzahlung überweisung lastschrift dauerauftrag gläubiger glaeubiger id erstmalig zeit kaufumsatz visa card datum
beitrag de einkauf ihr bei pp der die und""".split())
FIRMA = set("""gmbh ag kg co se ug ohg ev inc ltd llc bv nv sa sarl srl spa ab oy as plc corp bank sparkasse volksbank versicherung stadtwerke
stadt amt finanzamt kasse verein apotheke praxis shop store markt payments payment international europe deutschland germany services service
group holding media energie""".split())
DATUM = re.compile(r"\b(\d{4}-\d\d-\d\d|\d\d?\.\d\d?\.(?:\d{4}|\d\d))(?!\d)")
OHNE_DATUM = re.compile(DATUM.pattern + r"|\b\d\d?\.\d\d?\.(?!\d)")
BETRAG = re.compile(r"(?<![\w.,\-/:])-?(\d{1,3}(?:\.\d{3})+,\d{2}|\d+,\d{2}|\d+\.\d{1,2}|\d{1,6})(?![\w]|[.,]\d|-\d)")
KETTE = re.compile(r"\d(?:[ ./\-]?\d){7,}")
woerter = lambda s: {w for w in re.findall(r"[a-zäöüß]{4,}", s.lower()) if w not in ALLGEMEIN}
teile = lambda s: re.findall(r"[a-z0-9äöüß]+", s.lower().replace("\\n", " ").replace("\\\\", " "))
namensteile = lambda s: re.findall(r"[a-zäöüß\-]{2,}", s.lower())


def cent(s):
    s = re.sub(r"[€\s\u00a0+]|EUR", "", str(s))
    if "," in s:
        s = s.replace(".", "").replace(",", ".") if s.rfind(",") > s.rfind(".") else s.replace(",", "")
    try:
        return abs(round(float(s) * 100))
    except ValueError:
        return None


def tag(s):
    m = re.match(r"(\d{4})-(\d\d)-(\d\d)", s)
    if m:
        return "".join(m.groups())
    m = re.match(r"(\d\d?)\.(\d\d?)\.(\d{4}|\d\d)$", s.strip()[:10])
    return f"{m[3] if len(m[3]) == 4 else '20' + m[3]}{int(m[2]):02d}{int(m[1]):02d}" if m else None


def nichtssagend(ziffern):
    """Datumsangaben, Wiederholungen und erkennbar erfundene Folgen verraten nichts."""
    return bool(re.fullmatch(r"(19|20)\d\d(0[1-9]|1[0-2])(([0-2]\d|3[01])\d{0,6})?|([0-2]\d|3[01])(0[1-9]|1[0-2])(20)?\d\d", ziffern)
                or len(set(ziffern)) < 3 or LAUF5.search(ziffern) or any(ziffern in w for w in WERTE))


def nummern(zeile):
    z = zeile.lower()
    for w in re.findall(r"[a-z0-9]{6,}", z):
        d = re.sub(r"\D", "", w)
        if len(d) >= 6 and w.upper() not in WERTE and not nichtssagend(d):
            yield w
    for k in KETTE.findall(z):
        d = re.sub(r"\D", "", k)
        if not nichtssagend(d):
            yield d


def folgen(zeile):
    """Vier Wörter am Stück, darunter eine Zahl: So erkennt man abgeschriebenen Buchungstext."""
    w = teile(zeile)
    for i in range(len(w) - 3):
        g = tuple(w[i:i + 4])
        if any(any(c.isdigit() for c in x) for x in g) and sum(map(len, g)) >= 14 \
                and not all(x in FORMAT or re.fullmatch(r"\d{1,3}|(19|20)\d\d|\d\dt\d\d", x) for x in g):
            yield g


class Abgleich:
    """Alles, woran eine eigene Buchung wiederzuerkennen ist. Liegt nur im Arbeitsspeicher."""

    def __init__(self, texte, buchungen, namen, eigen=()):
        self.nummern, self.folgen, self.namen, self.konten = set(), set(), set(), set()
        self.tage, self.wortbetrag = collections.defaultdict(list), set()
        for t in texte:
            self.nummern.update(nummern(t))
            self.folgen.update(folgen(t))
            self.konten.update(i[:13] for i in ibans(t) if i not in WERTE and not LAUF6.search(i))
        for tage, betrag, text in buchungen:
            w = woerter(text)
            for d in tage:
                self.tage[(d, betrag)].append(w)
            if betrag >= 100 and betrag % 100 not in (0, 50, 95, 99, 90, 49):
                self.wortbetrag.update((x, betrag) for x in w)
        for n in set(namen):
            w = namensteile(n)
            if not 2 <= len(w) <= 6 or re.search(r"\d", n) or FIRMA & set(w) or ERFUNDEN.search(n):
                continue
            # Gemeinschaftskonten: „Erika und Karl Mustermann" sind zwei Personen mit einem Nachnamen.
            vornamen = {namensteile(t)[0] for t in re.split(r"(?i)\s(?:und|u\.|oder)\s|[&/,+]", n) if namensteile(t)}
            if len(w) <= 3 or len(vornamen) > 1:
                self.namen.update(p for v in vornamen - {w[-1]} if not {v, w[-1]} <= set(eigen) for p in ((v, w[-1]), (w[-1], v)))

    def zeile(self, z):
        if self.konten and any(k in z.replace(" ", "").upper() for k in self.konten):
            yield "eigene Kontonummer"
        if self.nummern & set(nummern(z)):
            yield "Nummer aus einer echten Buchung"
        if self.folgen & set(folgen(z)):
            yield "Wortlaut einer echten Buchung"
        w = woerter(z)
        if any((x, c) in self.wortbetrag for c in {cent(b) for b in BETRAG.findall(OHNE_DATUM.sub(" ", z))} for x in w):
            yield "Händler und Betrag einer echten Buchung"

    def name(self, z):
        w = namensteile(z)
        return next((p for p in zip(w, w[1:]) if p in self.namen), None)

    def buchungen(self, zeilen):
        """Datum, Betrag und Händlerwort derselben Buchung innerhalb von fünf Zeilen."""
        d = {n: {tag(x) for x in DATUM.findall(z)} - {None} for n, z in zeilen.items()}
        w = {n: woerter(z) for n, z in zeilen.items()}
        for n, z in zeilen.items():
            betraege = {cent(b) for b in BETRAG.findall(OHNE_DATUM.sub(" ", z))} - {None, 0}
            nah = [k for k in range(n - 5, n + 6) if k in zeilen]
            umfeld = set().union(*(w[k] for k in nah))
            if any(echt & umfeld for k in nah for t in d[k] for b in betraege for echt in self.tage.get((t, b), ())):
                yield n


def lade_abgleich():
    """Ohne App-Datenbank (fremder Rechner) gelten nur die Formatregeln. Ist sie da, aber unlesbar, bricht das hier ab."""
    texte, buchungen, namen = [], [], []
    if os.path.exists(DATENBANK):
        db = sqlite3.connect(f"file:{urllib.parse.quote(DATENBANK)}?mode=ro", uri=True, timeout=10)
        for (roh,) in db.execute("select raw_json from transactions where raw_json is not null"):
            x = json.loads(roh)
            felder = []

            def sammle(v):
                if isinstance(v, str):
                    felder.append(v)
                elif isinstance(v, dict):
                    [sammle(y) for y in v.values()]
                elif isinstance(v, list):
                    felder.append(" ".join(y for y in v if isinstance(y, str)))
                    [sammle(y) for y in v if not isinstance(y, str)]
            sammle(x)
            texte += felder
            a = x.get("amount")
            b = cent(a.get("amount") if isinstance(a, dict) else a)
            tage = {tag(v) for k, v in x.items() if "ate" in k and isinstance(v, str)} - {None}
            parteien = [x.get(k) for k in ("creditor", "debtor", "ultimateCreditor", "ultimateDebtor")]
            parteien = [t for n in parteien for t in ([n.get("name") or "", n.get("fullName") or ""] if isinstance(n, dict) else [n or ""])]
            namen += parteien
            if b and tage:
                buchungen.append((tage, b, " ".join([*parteien, str(x.get("remittanceInformation") or "")])))
        db.close()
    for quelle in liste("quellen"):
        if not os.path.isfile(quelle):
            sys.exit(f"Datenwächter: Die Quelle {quelle} fehlt. Bitte in {ordner()}/quellen berichtigen.")
        with open(quelle, "rb") as f:
            roh = f.read()
        try:
            t = roh.decode("utf-8-sig")
        except UnicodeDecodeError:
            t = roh.decode("latin-1")
        texte += t.splitlines()
        for z in csv.reader(io.StringIO(t), delimiter=";" if t[:2000].count(";") > t[:2000].count(",") else ","):
            tage = {tag(f) for f in z if len(f) < 26} - {None}
            for b in {cent(f) for f in z if re.fullmatch(r"[+\-]?[\d.]*\d[.,]\d\d?( ?(€|EUR))?", f.strip())} - {None, 0}:
                if tage:
                    buchungen.append((tage, b, " ".join(z)))
    return Abgleich(texte, buchungen, namen, namensteile(git("config", "--default", "", "user.name")))


# MARK: - Prüfung

class Pruefer:
    def __init__(self, abgleich=None, basis=None, lokal=True):
        self.abgleich, self.basis, self.funde = abgleich, basis, []
        self.gesperrt, self.harmlos = (set(liste("gesperrt")), set(liste("harmlos"))) if lokal else (set(), set())

    @functools.lru_cache(maxsize=None)
    def bekannt(self, name):
        """Steht der Name schon im geprüften Stand, etwa als Marke in der Händlerliste, ist er nicht neu."""
        return bool(self.basis) and subprocess.run(["git", "grep", "-qiE", r"[^[:alpha:]]+".join(map(re.escape, name)), self.basis],
                                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0

    def text(self, ort, zeilen, vergleichen=True):
        funde = collections.defaultdict(set)
        stuecke = ((n, z[i:i + 20000]) for n, z in zeilen.items() for i in range(0, len(z), 19000))
        for n, z in stuecke:
            funde[n].update(formatfunde(z))
            if KONTOAUSZUG.search(z) and not PROGRAMM.search(ort):
                funde[n].add("Kontoauszug")
            if self.gesperrt and any(kurz(w) in self.gesperrt for w in re.findall(r"[^\W\d_]{3,}", z)):
                funde[n].add("gesperrter Name")
            if self.abgleich and vergleichen:
                funde[n].update(self.abgleich.zeile(z))
                p = self.abgleich.name(z)
                if p and not self.bekannt(p):
                    funde[n].add("Name aus einer echten Buchung")
        if self.abgleich and vergleichen:
            for n in self.abgleich.buchungen(zeilen):
                funde[n].add("Datum, Betrag und Händler einer echten Buchung")
        for n in sorted(funde):
            if funde[n] and kurz(zeilen[n]) not in self.harmlos:
                self.funde.append(f"  {ort}:{n}  {', '.join(sorted(funde[n]))}  [{kurz(zeilen[n])}]")

    def datei(self, pfad, blob, zeilen, ort="", vergleichen=True):
        f = blob and dateifund(pfad, blob)
        if f:
            self.funde.append(f"  {ort}{pfad}  {f}  [{blob}]")
        if not UEBERSPRINGEN.search(pfad):
            self.text(ort + pfad, zeilen, vergleichen)

    def aenderungen(self, befehl, marke=None, geprueft=()):
        """Liest nur hinzugekommene Zeilen aus einem Diff. Mit Marke: mehrere Commits samt Text."""
        p = subprocess.Popen(["git", "-c", "core.quotePath=false", *befehl, "-p", "-U0", "--no-color", "--no-ext-diff", "--no-textconv",
                              "--no-renames", "--full-index"], stdout=subprocess.PIPE)
        pfad, blob = None, ""
        zeilen, nr, ort, nachricht, neu = {}, 0, "", None, True

        def fertig():
            nonlocal pfad, zeilen
            if pfad:
                self.datei(pfad, blob, zeilen, ort, neu)
            pfad, zeilen = None, {}
        for roh in p.stdout:
            z = roh.decode("utf-8", "replace").rstrip("\r\n")
            if marke and z.startswith(marke):
                fertig()
                if z == marke:
                    self.text(ort + "Commit-Text", dict(enumerate(nachricht, 1)), neu)
                    nachricht = None
                else:
                    ort, nachricht, neu = z[len(marke):][:9] + " ", [], z[len(marke):] not in geprueft
            elif nachricht is not None:
                nachricht.append(z)
            elif z.startswith("diff --git "):
                fertig()
                pfad, blob = z.split(" b/", 1)[-1].rstrip('"\t'), ""
            elif z.startswith("index ") and pfad and not zeilen:
                blob = z.split()[1].split("..")[1]
                if not int(blob, 16):  # gelöscht
                    pfad = None
            elif z.startswith("@@ "):
                nr = int(re.search(r"\+(\d+)", z)[1])
            elif z.startswith("+") and not z.startswith("+++ "):
                zeilen[nr] = z[1:]
                nr += 1
        fertig()
        if p.wait():
            sys.exit("Datenwächter: Git konnte die Änderungen nicht ausgeben.")

    def ende(self, was):
        if not self.funde:
            return 0
        print(f"Datenwächter: angehalten, {was} enthält vielleicht echte Umsatzdaten ({len(self.funde)} Stellen).", file=sys.stderr)
        print("\n".join(self.funde[:40]), file=sys.stderr)
        print("Beispiele immer erfinden, nie echte Daten verfremden. Ist eine Stelle nachweislich harmlos, entscheidet Maik:\n"
              f"Kennung in eckigen Klammern nach {ordner()}/harmlos, erfundene Werte nach scripts/datenwaechter-erlaubt.txt.", file=sys.stderr)
        return 1


def push():
    lokal = ordner()
    with open(os.path.abspath(__file__), "rb") as a, open(erlaubt_datei(), "rb") as b:
        stand = hashlib.sha256(a.read() + b.read()).hexdigest()[:16]
    vorher = [z.split() for z in liste("geprueft")]
    da = set(git("cat-file", "--batch-check=%(objectname) %(objecttype)", eingabe="\n".join(s for _, s in vorher).encode()).split()) if vorher else set()
    vorher = [(r, s) for r, s in vorher if s in da]
    alt, ziele = set(liste("alte-commits")), [z.split()[1] for z in sys.stdin if z.split() and set(z.split()[1]) != {"0"}]
    if not ziele:
        return 0
    if alt & set(git("rev-list", *ziele).split()):
        print("Datenwächter: angehalten. Diese Commits stehen auf der lokalen Sperrliste.\n"
              "Eigene Arbeit bitte mit git rebase auf main setzen, nicht zusammenführen.", file=sys.stderr)
        return 1
    offen = set(git("rev-list", *ziele, *(f"^{s}" for r, s in vorher if r == stand)).split())
    if offen:
        verglichen = set(git("rev-list", *(s for _, s in vorher)).split()) if vorher else set()
        basis = git("rev-list", "-1", *(s for _, s in vorher)).strip() if vorher else None
        p = Pruefer(lade_abgleich() if offen - verglichen else None, basis)
        marke = "@@@" + os.urandom(8).hex() + " "
        p.aenderungen(["log", "--diff-merges=first-parent", f"--format={marke}%H%n%B%n{marke}", *ziele,
                       *(f"^{s}" for r, s in vorher if r == stand)], marke, verglichen)
        for z in ziele:
            if git("cat-file", "-t", z).strip() == "tag":
                p.text("Tag-Text", dict(enumerate(git("cat-file", "-p", z).splitlines()[5:], 1)))
        if p.ende("der Push"):
            return 1
    with open(os.path.join(lokal, "geprueft"), "a", encoding="utf-8") as f:
        f.writelines(f"{stand} {git('rev-parse', z + '^{commit}').strip()}\n" for z in ziele)
    return 0


def befehl():
    """Vor jedem Terminalbefehl von Claude Code. Rückgabe 2 heißt: nicht ausführen."""
    b = json.load(sys.stdin).get("tool_input", {}).get("command", "")
    if re.search(r"\bgit\b", b) and re.search(r"--no-verify|core\.hooksPath|\bcommit\b[^|;&\n]*\s-[a-zA-Z]*n[a-zA-Z]*\b", b):
        print("Datenwächter: Die Hooks werden nicht umgangen. Funde beheben oder Maik fragen.", file=sys.stderr)
        return 2
    if not (re.search(r"\bgh\s+\w+", b) and re.search(r"\s(create|edit|comment|review|-[fFbnt]|--(raw-)?field|--input|--notes\S*|--body\S*|--title)\b", b)):
        return 0
    p = Pruefer(lade_abgleich(), "HEAD")
    p.text("Befehl", dict(enumerate(b.splitlines(), 1)))
    for pfad in re.findall(r"(?:--notes-file|--body-file|-F|--input)[ =]+[\"']?([^\s\"']+)", b):
        if os.path.isfile(pfad):
            with open(pfad, encoding="utf-8", errors="replace") as f:
                p.text(os.path.basename(pfad), dict(enumerate(f.read().splitlines(), 1)))
    return 2 if p.ende("der Text für GitHub") else 0


def einrichten():
    lokal, haken = ordner(), os.path.join(os.path.dirname(ordner()), "hooks")
    os.makedirs(lokal, mode=0o700, exist_ok=True)
    os.makedirs(haken, exist_ok=True)
    shutil.copyfile(os.path.abspath(__file__), os.path.join(lokal, "waechter.py"))
    shutil.copyfile(erlaubt_datei(), os.path.join(lokal, "erlaubt.txt"))
    for name, art in (("pre-commit", "--index"), ("commit-msg", '--nachricht "$1"'), ("pre-push", "--push")):
        p, neu = os.path.join(haken, name), f'#!/bin/sh\n# Datenwächter, siehe scripts/datenwaechter.py\nexec /usr/bin/python3 -I "$(git rev-parse --git-common-dir)/datenwaechter/waechter.py" {art}\n'
        if os.path.exists(p):
            with open(p, encoding="utf-8") as f:
                if "Datenwächter" not in f.read():
                    sys.exit(f"Datenwächter: {p} gibt es schon und ist nicht von mir. Bitte von Hand zusammenführen.")
        with open(p, "w", encoding="utf-8") as f:
            f.write(neu)
        os.chmod(p, 0o755)
    print("Datenwächter eingerichtet:", haken)
    return 0


def selbsttest():
    """Jede Regel muss anschlagen und der erfundene Zwilling durchgehen. Auch die schlechten Beispiele sind erfunden."""
    def schlecht(b, l):  # gültige Kontonummer ohne erkennbare Folge
        return next(f"{l}{i:02d}{b}" for i in range(2, 99) if int("".join(str(int(c, 36)) for c in b + l) + f"{i:02d}") % 97 == 1)
    paare = [
        (schlecht("701500000" + "908172635", "DE"), "DE73 4605 0001 0001 2345 67"),
        ("MC/" + "908172635", "MC/000012345"), ("Debitk.2 " + "2027-03", "Debitk.1 2030-01"), ("PP." + "8172.PP", "PP.1234.PP"),
        ("ELV" + "90817263", "ELV12345678"), ("17.03" + ". 18:42 KASSE", "05.01. 10:00 KASSE"), ("17.03" + ".2026 18:42", "05.01.2026 10:00"),
        ("Baecker/" + "/Neustadt/DE", "Baecker//Musterstadt/DE"), ("MARKT 90" + "\\\\NEUSTADT", "MARKT 12\\\\MUSTERSTADT"),
        ("CRV." + "Bakker/Dorpsweg 9/NL", "CRV.Testbakker/Weg 1/NL"), ("DE17" + "ZZZ00000908172", "DE98ZZZ09999999999"),
    ]
    for boese, gut in paare:
        assert list(formatfunde(boese)), f"nicht erkannt: {boese[:12]}"
        assert not list(formatfunde(gut)), f"zu Unrecht: {gut}"
    assert dateifund("umsaetze.csv", "0") and dateifund("foto.png", "0") and not dateifund("App/x.xcassets/a.png", "0")
    a = Abgleich(["Rechnung 4711-908172 Kunde 55 Quellwasser"], [({"20260317"}, 4273, "Quellwasser Laden")], ["Ada Quell", "Quell GmbH", "Bodo und Cleo Bach"])
    assert list(a.zeile("Ref 4711-908172")) and list(a.zeile("Quellwasser 42,73")) and not list(a.zeile("Quellwasser 40,00"))
    assert list(a.zeile("rechnung 4711 908172 kunde")) and a.name("von Quell, Ada") and not a.name("Quell GmbH") and a.name("Bodo Bach") and a.name("Cleo Bach")
    assert list(a.buchungen({1: "17.03.2026", 4: "Quellwasser", 5: "-42,73"})) and not list(a.buchungen({1: "17.03.2026", 9: "Quellwasser -42,73"}))
    print("Selbsttest bestanden")
    return 0


def main(arg):
    if arg[:1] == ["--einrichten"]:
        return einrichten()
    if arg[:1] == ["--selbsttest"]:
        return selbsttest()
    if arg[:1] == ["--push"]:
        return push()
    if arg[:1] == ["--befehl"]:
        return befehl()
    if arg[:1] == ["--alles"]:
        p = Pruefer(lokal=False)
        for z in git("ls-files", "-s", "-z").split("\0"):
            if not z or z.startswith("160000"):
                continue
            pfad, blob = z.split("\t", 1)[1], z.split()[1]
            roh = b""
            if os.path.isfile(pfad) and not UEBERSPRINGEN.search(pfad):
                with open(pfad, "rb") as f:
                    roh = f.read()
            p.datei(pfad, blob, {} if b"\0" in roh[:8000] else dict(enumerate(roh.decode("utf-8", "replace").splitlines(), 1)))
        return p.ende("der Stand")
    if arg[:1] not in (["--index"], ["--nachricht"], ["--text"]):
        sys.exit(__doc__)
    hat_head = subprocess.run(["git", "rev-parse", "-q", "--verify", "HEAD"], stdout=subprocess.DEVNULL).returncode == 0
    p = Pruefer(lade_abgleich(), "HEAD" if hat_head else None)
    if arg[0] == "--index":
        p.aenderungen(["diff", "--cached"])
        return p.ende("der Commit")
    if arg[0] == "--nachricht":
        with open(arg[1], encoding="utf-8", errors="replace") as f:
            zeilen = f.read().split("# ------------------------ >8")[0].splitlines()
        p.text("Commit-Text", dict(enumerate(zeilen, 1)))
        return p.ende("der Commit-Text")
    p.text("Text", dict(enumerate(sys.stdin.read().splitlines(), 1)))
    return p.ende("der Text")


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
