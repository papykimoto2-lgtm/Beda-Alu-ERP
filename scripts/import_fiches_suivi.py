#!/usr/bin/env python3
"""
Complément d'import — FICHE_DE_SUIVI_CHANTIER.xlsx  →  SQL (projets + chantier_materiel)

Génère des fichiers SQL idempotents pour les chantiers du classeur ABSENTS de la base :
  A. feuilles avec n° de facture (titre « … N°1309 … ») dont le n° n'existe pas dans projets.n_facture
  B. feuilles sans n° de facture, créées sous leur nom de feuille (« CHANTIER M KELE »)
Les chantiers déjà présents ne sont jamais modifiés. Rien n'est exécuté : le script n'écrit que des fichiers.

Usage :
  python3 scripts/import_fiches_suivi.py FICHE_DE_SUIVI_CHANTIER.xlsx [--out sortie] [--lot 40] [--dry-run]
Puis exécuter les fichiers sortie/import_NN.sql dans l'ordre (éditeur SQL Supabase), un fichier = une transaction.

Garanties :
  • idempotent : projet gardé par n° de facture normalisé (chiffres, zéros de tête ignorés) ou par (libellé, source) ;
    lignes insérées seulement si le projet n'a encore aucune ligne de matériel.
  • valeurs échappées (dollar-quoting) ; aucune valeur du classeur n'est interprétée comme du SQL.
  • client_id et type_chantier laissés vides (rattachement et « Typage en masse » à faire dans l'ERP).
"""
import argparse, datetime as dt, os, re, sys, unicodedata, collections

try:
    import openpyxl
except ImportError:
    sys.exit("openpyxl requis : pip install openpyxl")

SRC_PROJET = "Import FICHE_DE_SUIVI_CHANTIER 2021-2022 (complément)"
SRC_MAT = "Import fiches 2021-2022 (complément)"
IGNORER_FEUILLE = re.compile(r"^(feuil\d*|avoir|liste des chantiers|.*\btotal\b.*|point vitre.*|statut.*)$", re.I)
STATUTS = {  # variantes → forme déjà utilisée en base
    "PAYE EN ESPECE": "PAYE EN ESPECES", "PAYE EN ESPECES": "PAYE EN ESPECES", "PAYE EN ESPACE": "PAYE EN ESPECES",
    "PAYER EN ESPECE": "PAYE EN ESPECES", "PAYE PAR ESPECE": "PAYE EN ESPECES", "PAYE": "PAYE",
    "PAYE PAR CHEQUE": "PAYE PAR CHEQUE", "REGLEMENT PARTIEL": "REGLEMENT PARTIEL",
}


def dq(v):
    """Littéral SQL texte sûr (dollar-quoting à étiquette unique)."""
    if v is None or str(v).strip() == "":
        return "null"
    s = str(v)
    tag = "q"
    while f"${tag}$" in s:
        tag += "q"
    return f"${tag}${s}${tag}$"


def num(v):
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        return None
    return str(int(v)) if v == int(v) else format(round(float(v), 4), "f").rstrip("0").rstrip(".")


def qte_pu(l):
    """montant est une colonne générée (coalesce(q,1)*coalesce(pu,0)) : on recalcule q/pu pour conserver le montant du fichier."""
    q, pu, mt = l["q"], l["pu"], l["mt"]
    if mt is None:
        return q, pu
    if not q:
        return 1, mt
    if pu is None or abs(q * pu - mt) > 0.5:
        return q, round(mt / q, 6)
    return q, pu


def nf_norm(s):
    return re.sub(r"\D", "", s or "").lstrip("0")


def _h(v):
    return re.sub(r"\s+", " ", str(v or "")).strip().upper()


def detecter_colonnes(ws):
    """Colonnes par en-tête (le fichier a ≥ 5 mises en page). P.U est toujours juste avant MT."""
    for i, r in enumerate(ws.iter_rows(min_row=1, max_row=40, values_only=True), 1):
        h = [_h(v) for v in r]
        qh = next((x for x in ("QTE", "QT") if x in h), None)
        if qh and "MT" in h:
            q, mt = h.index(qh), h.index("MT")
            pu = mt - 1
            txt = list(range(q + 1, pu))
            frs = next((j for j in txt if re.search(r"FRS|FSRS|FOURN", h[j])), None)
            if frs is None and len(txt) >= 2:
                frs = txt[-1]
            des = [j for j in txt if j != frs]
            idx = lambda pre: next((j for j, x in enumerate(h) if j > mt and x.startswith(pre)), None)
            li = next((j for j, x in enumerate(h) if j > mt and x in ("LIVRAISON", "STATUT") and j != idx("STATUT")), None)
            return dict(row=i, q=q, mt=mt, pu=pu, des=des, frs=frs, st=idx("STATUT"), dp=idx("DATE"), li=li)
    return None


def lire_lignes(ws):
    c = detecter_colonnes(ws)
    if c is None:
        return []
    g = lambda r, j: r[j] if j is not None and j < len(r) else None
    L = []
    for r in ws.iter_rows(min_row=c["row"] + 1, values_only=True):
        q, pu, mt = g(r, c["q"]), g(r, c["pu"]), g(r, c["mt"])
        d = next((r[j] for j in reversed(c["des"]) if j < len(r) and r[j] is not None and str(r[j]).strip()), None)
        f, st, dp, li = g(r, c["frs"]), g(r, c["st"]), g(r, c["dp"]), g(r, c["li"])
        if d is None:
            continue
        des = str(d).strip()
        up = des.upper()
        if not des or up == "DESIGNATION" or "TOTAL" in up:
            continue
        q_ok = isinstance(q, (int, float)) and not isinstance(q, bool)
        mt_ok = isinstance(mt, (int, float)) and not isinstance(mt, bool)
        if not q_ok and not mt_ok:
            continue
        if not mt_ok and q_ok and isinstance(pu, (int, float)):
            mt = q * pu
        stt = STATUTS.get(re.sub(r"\s+", " ", str(st or "").strip().upper()))
        dpp = dp.date().isoformat() if isinstance(dp, (dt.datetime, dt.date)) else None
        liv = str(li).strip().upper() if li and str(li).strip().upper() in ("LIVRE", "NON", "OUI") else None
        L.append(dict(q=q if q_ok else None, des=des[:500], f=(str(f).strip()[:200] if f else None),
                      pu=pu if isinstance(pu, (int, float)) and not isinstance(pu, bool) else None,
                      mt=mt if isinstance(mt, (int, float)) and not isinstance(mt, bool) else None, st=stt, dp=dpp, li=liv))
    return L


def date_titre(t):
    m = re.search(r"(\d{2})/(\d{2})/(\d{4})", t or "")
    if not m:
        return None
    try:
        return dt.date(int(m[3]), int(m[2]), int(m[1])).isoformat()
    except ValueError:
        return None


def nettoyer_nom(nom):
    return re.sub(r"\s+", " ", nom).strip()


def collecter(path):
    wb = openpyxl.load_workbook(path, data_only=True)
    groupes = collections.OrderedDict()   # clé : ('nf', n°) ou ('nom', nom normalisé)
    ignorees = []
    for ws in wb.worksheets:
        nom = nettoyer_nom(ws.title)
        titre = str(ws["A1"].value or "").strip()
        lignes = lire_lignes(ws)
        if IGNORER_FEUILLE.match(nom) or not lignes:
            ignorees.append((nom, "feuille non chantier" if IGNORER_FEUILLE.match(nom) else "aucune ligne de matériel"))
            continue
        m = re.search(r"N\s*°\s*(\d+)", titre) or re.search(r"(?<!\d)(\d{4,6})\s*(?:TP|ALU|INOX|IONX)?\s*$", nom)
        nf = m.group(1) if m else None
        cle = ("nf", nf_norm(nf)) if nf and nf_norm(nf) else ("nom", unicodedata.normalize("NFKD", nom).upper())
        g = groupes.setdefault(cle, dict(nf=nf, noms=[], date=None, lignes=[]))
        g["noms"].append(nom)
        g["date"] = g["date"] or date_titre(titre)
        g["lignes"].extend(lignes)
    return groupes, ignorees


def sql_chantier(cle, g):
    if cle[0] == "nf":
        nf = g["nf"]
        libelle = f"Fiche N{nf}" + (f" - {g['date']}" if g["date"] else "")
        garde = f"ltrim(regexp_replace(coalesce(n_facture,''),'\\D','','g'),'0') = {dq(cle[1])}"
        nfac = dq("N°" + nf)
        garde_lib = f"({garde})"
    else:
        libelle = g["noms"][0]
        nfac = "null"
        garde_lib = f"(libelle = {dq(libelle)})"
    p = (f"insert into public.projets(libelle, n_facture, date_debut, etape, source)\n"
         f"select {dq(libelle)}, {nfac}, {dq(g['date'])}::date, 'en_attente', {dq(SRC_PROJET)}\n"
         f" where not exists (select 1 from public.projets where {garde_lib});")
    vals = ",\n".join(
        f"({i},{num(qte_pu(l)[0]) or 'null'},{dq(l['des'])},{dq(l['f'])},{num(qte_pu(l)[1]) or 'null'},{dq(l['st'])},{dq(l['dp'])}::date,{dq(l['li'])})"
        for i, l in enumerate(g["lignes"], 1))
    cible = (f"p.libelle = {dq(libelle)} and p.source = {dq(SRC_PROJET)}" if cle[0] == "nom"
             else f"ltrim(regexp_replace(coalesce(p.n_facture,''),'\\D','','g'),'0') = {dq(cle[1])} and p.source = {dq(SRC_PROJET)}")
    m = (f"insert into public.chantier_materiel(projet_id, ordre, quantite, designation, fournisseur, prix_unitaire, statut_paiement, date_paiement, livraison, source)\n"
         f"select p.id, v.o, v.q::numeric, v.d, v.f, v.pu::numeric, v.st, v.dp, v.li, {dq(SRC_MAT)}\n"
         f"  from public.projets p,\n  (values\n{vals}\n  ) as v(o,q,d,f,pu,st,dp,li)\n"
         f" where {cible}\n"
         f"   and not exists (select 1 from public.chantier_materiel m where m.projet_id = p.id);")
    return libelle, p + "\n" + m + "\n"


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("xlsx"); ap.add_argument("--out", default="import_sql"); ap.add_argument("--lot", type=int, default=40, help="chantiers par fichier SQL")
    ap.add_argument("--exclude", help="fichier : n° facture normalisés déjà en base (séparés par virgule/ligne)")
    ap.add_argument("--dry-run", action="store_true", help="n'écrit rien, affiche le récapitulatif")
    a = ap.parse_args()
    groupes, ignorees = collecter(a.xlsx)
    if a.exclude:
        ex = set(re.split(r"[\s,]+", open(a.exclude, encoding="utf-8").read().strip()))
        groupes = collections.OrderedDict((k, g) for k, g in groupes.items() if not (k[0] == "nf" and k[1] in ex))
    nA = sum(1 for k in groupes if k[0] == "nf"); nB = len(groupes) - nA
    nl = sum(len(g["lignes"]) for g in groupes.values()); mt = sum((l["mt"] or 0) for g in groupes.values() for l in g["lignes"])
    print(f"Chantiers candidats : {len(groupes)} (avec n° facture : {nA}, sans : {nB}) · lignes : {nl} · montant : {round(mt):,} FCFA".replace(",", " "))
    print(f"Feuilles ignorées : {len(ignorees)}" + "".join(f"\n  - {n} ({r})" for n, r in ignorees[:15]))
    print("Les chantiers déjà en base seront sautés à l'exécution (gardes SQL).")
    if a.dry_run:
        return
    os.makedirs(a.out, exist_ok=True)
    items = list(groupes.items())
    for n, i in enumerate(range(0, len(items), a.lot), 1):
        corps = []
        for cle, g in items[i:i + a.lot]:
            lib, s = sql_chantier(cle, g)
            corps.append(f"-- {lib}  ({len(g['lignes'])} lignes ; feuille(s) : {', '.join(g['noms'])})\n{s}")
        with open(os.path.join(a.out, f"import_{n:02d}.sql"), "w", encoding="utf-8") as f:
            f.write("-- Complément d'import FICHE_DE_SUIVI_CHANTIER — idempotent, ne touche pas aux chantiers existants\nbegin;\n\n" + "\n".join(corps) + "\ncommit;\n")
    with open(os.path.join(a.out, "verification.sql"), "w", encoding="utf-8") as f:
        f.write(f"-- À lancer après les imports : doit afficher les volumes insérés\n"
                f"select count(*) projets, (select count(*) from public.chantier_materiel where source = {dq(SRC_MAT)}) lignes,\n"
                f"       (select coalesce(sum(montant),0) from public.chantier_materiel where source = {dq(SRC_MAT)}) montant\n"
                f"  from public.projets where source = {dq(SRC_PROJET)};\n")
    print(f"{(len(items) + a.lot - 1) // a.lot} fichier(s) SQL écrits dans {a.out}/ (+ verification.sql). Rien n'a été exécuté.")


if __name__ == "__main__":
    main()
