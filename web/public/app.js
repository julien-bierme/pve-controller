//
// Auteur       : Julien Bierme
// Fichier      : app.js
// Description  : Client JS sobre avec filtrage de logs et suivi Repli/Backups
// Usage        : Charge par index.html
// Dependances  : API locale /api/status, /api/action, /api/logs
//
////////////////////////////////////////////////////////////////////////////////

// ------------------------------------ //
//    DEBUT      app                    //
// ------------------------------------ //


// -------------------------------------------------------------------------- //
// Initialisation                                                             //
// -------------------------------------------------------------------------- //

var TIMER_POLL = null;
var JOB_EN_COURS = false;
var URL_ATTENTE_OUVERTURE = "";
var DERNIER_LOG_BRUT = "";
var MODE_COURANT_MEMOIRE = "";


// -------------------------------------------------------------------------- //
// Fonctions                                                                  //
// -------------------------------------------------------------------------- //

// @description Assigne du texte dans un element DOM
// @arg $1 string Identifiant de l'element HTML
// @arg $2 string Texte a afficher
// @return void
// @example
//   FN_TEXTE("sum-nodes", "PVE1 allume");
function FN_TEXTE(ID_ELEM, VALEUR)
{
  var ELEM = document.getElementById(ID_ELEM);
  if (ELEM)
  {
    ELEM.textContent = (VALEUR !== undefined && VALEUR !== null) ? VALEUR : "--";
  }
}

// @description Met a jour une pastille de statut HTML
// @arg $1 string Identifiant de l'element
// @arg $2 string Texte du statut
// @arg $3 string Classe CSS (pill-ok, pill-warn, pill-danger, pill-info)
// @return void
// @example
//   FN_PASTILLE("badge-pve1", "ALLUME", "pill-ok");
function FN_PASTILLE(ID_ELEM, TEXTE, CLASSE_CSS)
{
  var ELEM = document.getElementById(ID_ELEM);
  if (ELEM)
  {
    ELEM.textContent = TEXTE;
    ELEM.className = "status-pill " + CLASSE_CSS;
  }
}

// @description Formate une duree en secondes (ex: 14m 20s)
// @arg $1 int Nombre de secondes
// @return string Duree lisible
// @example
//   var TXT = FN_FORMATER_DUREE(900);
function FN_FORMATER_DUREE(SECONDES)
{
  var SEC = parseInt(SECONDES || 0, 10);
  if (SEC <= 0)
  {
    return "0s";
  }
  var HEURES = Math.floor(SEC / 3600);
  var MINUTES = Math.floor((SEC % 3600) / 60);
  var RESTE = SEC % 60;
  if (HEURES > 0)
  {
    return HEURES + "h " + MINUTES + "m";
  }
  if (MINUTES > 0)
  {
    return MINUTES + "m " + RESTE + "s";
  }
  return RESTE + "s";
}

// @description Formate un timestamp Epoch Unix en date/heure locale + age
// @arg $1 int Timestamp Unix en secondes
// @return string Date formatee
// @example
//   var DT = FN_FORMATER_EPOCH(1794200402);
function FN_FORMATER_EPOCH(EPOCH_SEC)
{
  var TS = parseInt(EPOCH_SEC || 0, 10);
  if (TS <= 0)
  {
    return "Jamais";
  }
  var DATE_OBJ = new Date(TS * 1000);
  var AGE_SEC = Math.max(0, Math.floor(Date.now() / 1000) - TS);
  var HEURE = DATE_OBJ.toLocaleString("fr-FR", {
    day: "2-digit",
    month: "2-digit",
    hour: "2-digit",
    minute: "2-digit"
  });
  return HEURE + " (il y a " + FN_FORMATER_DUREE(AGE_SEC) + ")";
}

// @description Remplit le tableau des applications et CT Web (Section 1)
// @arg $1 array Liste des objets web_guests
// @return void
// @example
//   FN_AFFICHER_CT_WEB(CLUSTER.web_guests);
function FN_AFFICHER_CT_WEB(LISTE_WEB)
{
  var TBODY = document.getElementById("web-guests-tbody");
  if (!TBODY)
  {
    return;
  }
  TBODY.innerHTML = "";

  if (!Array.isArray(LISTE_WEB) || LISTE_WEB.length === 0)
  {
    TBODY.innerHTML = (
      '<tr><td colspan="6" class="muted-cell">Aucun CT Web configuré</td></tr>'
    );
    return;
  }

  for (var I = 0; I < LISTE_WEB.length; I++)
  {
    var CT = LISTE_WEB[I];
    var TR = document.createElement("tr");

    var PILL_WEB = '<span class="status-pill pill-danger">PVE ÉTEINT</span>';
    var TEXTE_BTN = "Réveiller PVE & Démarrer";
    var CLASSE_BTN = "btn btn-action";

    if (CT.web_ready)
    {
      PILL_WEB = (
        '<span class="status-pill pill-ok">EN LIGNE (:' + CT.web_port + ')</span>'
      );
      TEXTE_BTN = "Ouvrir " + CT.name;
      CLASSE_BTN = "btn btn-success";
    }
    else if (CT.node_online && CT.status === "running")
    {
      PILL_WEB = '<span class="status-pill pill-warn">PORT FERMÉ</span>';
      TEXTE_BTN = "Vérifier / Ouvrir";
    }
    else if (CT.node_online)
    {
      PILL_WEB = '<span class="status-pill pill-warn">CT ÉTEINT</span>';
      TEXTE_BTN = "Démarrer CT & Ouvrir";
    }

    var ACTIVITE = "Inactif (Prêt pour veille auto)";
    if (Array.isArray(CT.idle_blockers) && CT.idle_blockers.length > 0)
    {
      ACTIVITE = CT.idle_blockers.join(" | ");
    }

    TR.innerHTML = (
      "<td><strong>CT " + CT.vmid + " — " + CT.name + "</strong><br>"
      + '<span style="color:#475569;font-size:11px">'
      + (CT.description || CT.web_url) + "</span></td>"
      + "<td><strong>" + CT.current_node + "</strong> (" + CT.ip + ")</td>"
      + "<td>" + PILL_WEB + "</td>"
      + "<td><strong>" + (CT.net_kbps || 0) + " KB/s</strong></td>"
      + "<td>" + ACTIVITE + "</td>"
      + '<td class="col-action"></td>'
    );

    var CELL_ACTION = TR.querySelector(".col-action");
    var BTN = document.createElement("button");
    BTN.type = "button";
    BTN.className = CLASSE_BTN;
    BTN.textContent = TEXTE_BTN;

    (function(INVITE)
    {
      BTN.addEventListener("click", function()
      {
        if (INVITE.web_ready)
        {
          window.open(INVITE.web_url, "_blank", "noopener");
          return;
        }
        URL_ATTENTE_OUVERTURE = INVITE.web_url;
        FN_ENVOYER_ACTION({
          action: "wake_guest",
          vmid: String(INVITE.vmid)
        });
      });
    })(CT);

    CELL_ACTION.appendChild(BTN);
    TBODY.appendChild(TR);
  }
}

// @description Remplit les tableaux de Replications ZFS et Backups (Section 4)
// @arg $1 object Rapport replication
// @arg $2 object Rapport backups
// @return void
// @example
//   FN_AFFICHER_REPLI_ET_BACKUPS(REPL, BACKUPS);
function FN_AFFICHER_REPLI_ET_BACKUPS(REPL, BACKUPS)
{
  var TBODY_R = document.getElementById("repl-tbody");
  if (TBODY_R)
  {
    TBODY_R.innerHTML = "";
    var JOBS = (REPL && REPL.jobs_detail) ? REPL.jobs_detail : [];
    if (JOBS.length === 0)
    {
      TBODY_R.innerHTML = (
        '<tr><td colspan="6" class="muted-cell">Aucun job pvesr</td></tr>'
      );
    }
    else
    {
      for (var I = 0; I < JOBS.length; I++)
      {
        var J = JOBS[I];
        var TR = document.createElement("tr");
        var PILL = '<span class="status-pill pill-ok">ACTIF (OK)</span>';
        if (J.running_pid)
        {
          PILL = '<span class="status-pill pill-info">EN COURS</span>';
        }
        else if (J.disable === 1)
        {
          PILL = '<span class="status-pill pill-neutral">SUSPENDU</span>';
        }
        else if (J.fail_count > 0)
        {
          PILL = (
            '<span class="status-pill pill-danger">ERREUR ('
            + J.fail_count + ')</span>'
          );
        }

        var DUREE = J.duration ? Math.round(J.duration) + "s" : "--";
	if (REPL && REPL.from_cache)
        {
          PILL = '<span class="status-pill pill-neutral">DERNIER ÉTAT (PVE ÉTEINTS)</span>';
        }
        TR.innerHTML = (
          "<td><strong>" + J.id + "</strong> (CT/VM " + J.guest + ")</td>"
          + "<td>" + (J.source || "?") + " &rarr; " + J.target + "</td>"
          + "<td><code>" + (J.schedule || "*/15") + "</code></td>"
          + "<td>" + FN_FORMATER_EPOCH(J.last_sync) + "</td>"
          + "<td>" + DUREE + "</td>"
          + "<td>" + PILL + "</td>"
        );
        TBODY_R.appendChild(TR);
      }
    }
  }

  var BOX_SCHED = document.getElementById("backup-schedules-box");
  if (BACKUPS && BACKUPS.from_cache)
  {
    BOX_SCHED.textContent = "[PVE éteints — dernier relevé] " + BOX_SCHED.textContent;
  }
  var SCHEDS = (BACKUPS && BACKUPS.schedules) ? BACKUPS.schedules : [];
  if (BOX_SCHED)
  {
    if (SCHEDS.length === 0)
    {
      BOX_SCHED.textContent = "Aucune tâche de sauvegarde planifiée.";
    }
    else
    {
      var LIGNES_S = [];
      for (var K = 0; K < SCHEDS.length; K++)
      {
        var S = SCHEDS[K];
        LIGNES_S.push(
          "Planification : Stockage=" + S.storage
          + " | Horaire=" + S.schedule
          + " | Invités=" + S.vmid
          + " | Repeat-missed=" + (S.repeat_missed ? "Oui" : "Non")
        );
      }
      BOX_SCHED.textContent = LIGNES_S.join("  ||  ");
    }
  }

  var TBODY_B = document.getElementById("backups-tbody");
  if (TBODY_B)
  {
    TBODY_B.innerHTML = "";
    var RUNS = (BACKUPS && BACKUPS.recent_runs) ? BACKUPS.recent_runs : [];
    if (RUNS.length === 0)
    {
      TBODY_B.innerHTML = (
        '<tr><td colspan="6" class="muted-cell">Aucun historique vzdump</td></tr>'
      );
    }
    else
    {
      for (var M = 0; M < RUNS.length; M++)
      {
        var R = RUNS[M];
        var TR_B = document.createElement("tr");
        var PILL_B = '<span class="status-pill pill-ok">OK</span>';
        if (R.status === "RUNNING")
        {
          PILL_B = '<span class="status-pill pill-info">EN COURS</span>';
        }
        else if (R.status !== "OK")
        {
          PILL_B = '<span class="status-pill pill-danger">' + R.status + '</span>';
        }
        var ORIGINE = (R.user === "root@pam") ? "Auto / Système" : R.user;
        TR_B.innerHTML = (
          "<td>" + FN_FORMATER_EPOCH(R.starttime) + "</td>"
          + "<td><strong>" + R.vmid + "</strong></td>"
          + "<td>" + R.node + "</td>"
          + "<td>" + ORIGINE + "</td>"
          + "<td>" + (R.duration !== null ? R.duration + "s" : "En cours") + "</td>"
          + "<td>" + PILL_B + "</td>"
        );
        TBODY_B.appendChild(TR_B);
      }
    }
  }
}

// @description Genere une pastille HTML pour un type de backup externe
// @arg $1 object Objet etat d'un type (full_img, zfs_sync ou projects)
// @return string Code HTML de la pastille
// @example
//   var HTML = FN_PASTILLE_BACKUP_EXT(M.zfs_sync);
function FN_PASTILLE_BACKUP_EXT(ITEM)
{
  if (!ITEM || ITEM.status === "NEVER")
  {
    return '<span class="status-pill pill-neutral">JAMAIS</span>';
  }
  if (ITEM.status === "DISABLED")
  {
    return '<span class="status-pill pill-neutral">N/A</span>';
  }
  if (ITEM.status === "OK")
  {
    var DETAIL = (ITEM.size_mb || 0) + " Mo, " + (ITEM.age_days || 0) + "j";
    if (ITEM.snap_count)
    {
      DETAIL += " | " + ITEM.snap_count + " snap(s)";
    }
    return '<span class="status-pill pill-ok">OK (' + DETAIL + ")</span>";
  }
  if (ITEM.status === "EXPIRED")
  {
    var LIM = ITEM.max_age_days || 7;
    return (
      '<span class="status-pill pill-warn">EXPIRE ('
      + (ITEM.age_days || 0) + "j &gt; " + LIM + "j)</span>"
    );
  }
  var ERR = String(ITEM.error || "").replace(/"/g, "&quot;");
  return '<span class="status-pill pill-danger" title="' + ERR + '">ECHEC</span>';
}

// @description Remplit le tableau des sauvegardes externes (Pi et VM externes)
// @arg $1 object Rapport CLUSTER.external_backups issu de la Sonde 10
// @return void
// @example
//   FN_AFFICHER_BACKUPS_EXTERNES(CLUSTER.external_backups);
function FN_AFFICHER_BACKUPS_EXTERNES(EXT)
{
  var TBODY = document.getElementById("ext-backups-tbody");
  if (!TBODY)
  {
    return;
  }
  TBODY.innerHTML = "";

  if (!EXT || !Array.isArray(EXT.machines) || EXT.machines.length === 0)
  {
    FN_PASTILLE("ext-bkp-global-badge", "INACTIF", "pill-neutral");
    TBODY.innerHTML = (
      '<tr><td colspan="6" class="muted-cell">Aucune sauvegarde externe configuree</td></tr>'
    );
    return;
  }

  FN_PASTILLE(
    "ext-bkp-global-badge",
    EXT.all_healthy ? "CONFORME" : "ANOMALIE / EXPIRE",
    EXT.all_healthy ? "pill-ok" : "pill-danger"
  );

  for (var I = 0; I < EXT.machines.length; I++)
  {
    var M = EXT.machines[I];
    var DATE_TXT = M.last_timestamp
      ? M.last_timestamp.replace("T", " ").slice(0, 16)
      : "Jamais";
    var TR = document.createElement("tr");
    TR.innerHTML = (
      "<td><strong>" + M.name + "</strong></td>"
      + "<td>" + DATE_TXT + "</td>"
      + "<td>" + FN_FORMATER_DUREE(M.total_duration_sec) + "</td>"
      + "<td>" + FN_PASTILLE_BACKUP_EXT(M.full_img) + "</td>"
      + "<td>" + FN_PASTILLE_BACKUP_EXT(M.zfs_sync) + "</td>"
      + "<td>" + FN_PASTILLE_BACKUP_EXT(M.projects) + "</td>"
    );
    TBODY.appendChild(TR);
  }
}

// @description Remplit le tableau d'inventaire des VM et CT (Section 5)
// @arg $1 array Liste des invites
// @return void
// @example
//   FN_AFFICHER_TABLEAU_INVITES(GUESTS.guests);
function FN_AFFICHER_TABLEAU_INVITES(LISTE_INVITES)
{
  var TBODY = document.getElementById("guests-tbody");
  if (!TBODY)
  {
    return;
  }
  TBODY.innerHTML = "";

  if (!Array.isArray(LISTE_INVITES) || LISTE_INVITES.length === 0)
  {
    TBODY.innerHTML = (
      '<tr><td colspan="9" class="muted-cell">Aucun CT/VM trouvé</td></tr>'
    );
    return;
  }

  for (var I = 0; I < LISTE_INVITES.length; I++)
  {
    var G = LISTE_INVITES[I];
    var TR = document.createElement("tr");
    var PILL_ST = (G.status === "running") ? "pill-ok" : "pill-neutral";
    var PILL_HM = G.on_home_node ? "pill-ok" : "pill-warn";

    TR.innerHTML = (
      "<td><strong>" + G.vmid + "</strong></td>"
      + "<td>" + G.name + "</td>"
      + "<td>" + G.type + "</td>"
      + '<td><span class="status-pill ' + PILL_ST + '">' + G.status + "</span></td>"
      + "<td><strong>" + G.current_node + "</strong></td>"
      + '<td><span class="status-pill ' + PILL_HM + '">' + G.home_node + "</span></td>"
      + "<td>" + (G.onboot === 1 ? "Oui (onboot=1)" : "Non (onboot=0)") + "</td>"
      + "<td>" + (G.startup_order === 9999 ? "Défaut" : G.startup_order) + "</td>"
      + "<td>" + (G.is_locked ? G.lock : "Aucun") + "</td>"
    );
    TBODY.appendChild(TR);
  }
}

// @description Filtre le log Ansible brut pour n'afficher que les etapes cles
// @arg $1 string Contenu brut du fichier de log
// @return string Contenu simplifie et lisible
// @example
//   var SIMPLE = FN_SIMPLIFIER_LOG(LOG_BRUT);
function FN_SIMPLIFIER_LOG(TEXTE_BRUT)
{
  if (!TEXTE_BRUT)
  {
    return "Aucun journal.";
  }
  var LIGNES = TEXTE_BRUT.split("\n");
  var RETENUES = [];

  for (var I = 0; I < LIGNES.length; I++)
  {
    var L = LIGNES[I];
    if (
      L.indexOf("===") === 0
      || L.indexOf("Commande :") === 0
      || L.indexOf("Transition vers :") !== -1
      || L.indexOf("Mode actif :") !== -1
      || L.indexOf("Etat noeuds:") !== -1
      || L.indexOf("Demarrage de la maintenance") !== -1
      || L.indexOf("Maintenance quotidienne terminee") !== -1
      || L.indexOf("[REPLICATION]") !== -1
      || L.indexOf("[BACKUP]") !== -1
      || L.indexOf("fatal:") === 0
      || L.indexOf("[ERROR]:") === 0
      || L.indexOf("Echec ") === 0
    )
    {
      RETENUES.push(L);
    }
    else if (L.indexOf("TASK [") === 0)
    {
      var NOM_TACHE = L.replace(/^TASK \[/, "").replace(/\].*$/, "");
      if (NOM_TACHE.indexOf("Audit - ") === -1 && NOM_TACHE.indexOf("Sonde ") === -1)
      {
        RETENUES.push("-> Étape : " + NOM_TACHE);
      }
    }
  }
  return RETENUES.join("\n");
}

// @description Affiche le journal sans forcer le scroll si non demande
// @arg $1 string Contenu brut du journal
// @return void
// @example
//   FN_RENDRE_LOG(DONNEES.log);
function FN_RENDRE_LOG(BRUT)
{
  var PRE = document.getElementById("ansible-log-output");
  if (!PRE)
  {
    return;
  }

  var MODE_SIMPLE = document.getElementById("opt-log-simple").checked;
  var AUTO_SCROLL = document.getElementById("opt-log-autoscroll").checked;
  var TEXTE_FINAL = MODE_SIMPLE ? FN_SIMPLIFIER_LOG(BRUT) : (BRUT || "Aucun journal.");

  if (PRE.textContent === TEXTE_FINAL)
  {
    return;
  }

  var ETAIT_EN_BAS = (
    (PRE.scrollHeight - PRE.scrollTop - PRE.clientHeight) < 40
  );

  PRE.textContent = TEXTE_FINAL;

  if (AUTO_SCROLL && (ETAIT_EN_BAS || JOB_EN_COURS))
  {
    PRE.scrollTop = PRE.scrollHeight;
  }
}

// @description Active ou desactive les boutons d'action pendant une tache
// @arg $1 bool True pour verrouiller les boutons d'action
// @return void
// @example
//   FN_VERROUILLER_BOUTONS(true);
function FN_VERROUILLER_BOUTONS(VERROUILLE)
{
  var SELECTEURS = [
    "#btn-probe",
    "#btn-daily-maint",
    "#btn-wake-pve1",
    "#btn-wake-pve2",
    "#btn-wake-all",
    "#btn-off-pve1",
    "#btn-off-pve2",
    "#btn-restore-mode",
    ".btn-mode[data-mode]"
  ];
  for (var S = 0; S < SELECTEURS.length; S++)
  {
    var LISTE = document.querySelectorAll(SELECTEURS[S]);
    for (var J = 0; J < LISTE.length; J++)
    {
      LISTE[J].disabled = VERROUILLE;
    }
  }
}

// @description Met a jour toute l'interface a partir de /api/status
// @arg $1 object Objet JSON renvoye par GET /api/status
// @return void
// @example
//   FN_METTRE_A_JOUR_UI(DONNEES);
function FN_METTRE_A_JOUR_UI(DONNEES)
{
  var MODE_ACTIF = DONNEES.active_mode || "unknown";
  var RESUME_MODE = DONNEES.mode_summary || {};
  var CLUSTER = DONNEES.cluster || {};
  var REACH = CLUSTER.reachability || {};
  var NOEUDS = REACH.nodes || {};
  var QUORUM = CLUSTER.quorum || {};
  var HA = CLUSTER.ha || {};
  var REPL = CLUSTER.replication || {};
  var GUESTS = CLUSTER.guests || {};
  var ACT = CLUSTER.activity || {};
  var BACKUPS = CLUSTER.backups || {};

  FN_TEXTE("last-audit-time", "Dernier relevé : " + (CLUSTER.timestamp || "--"));
  FN_PASTILLE(
    "active-mode-badge",
    "MODE ACTIF : " + MODE_ACTIF.toUpperCase(),
    "pill-info"
  );

  MODE_COURANT_MEMOIRE = MODE_ACTIF;
  var CONFORMITE = DONNEES.mode_compliance || {
    compliant: true,
    maintenance_active: false,
    reasons: []
  };
  var JOB_ACTIF = Boolean(DONNEES.job && DONNEES.job.running);
  var PROBE_ACTIF = Boolean(DONNEES.probe_status && DONNEES.probe_status.running);
  var BOX_ALERTE = document.getElementById("compliance-alert-box");
  var UL_RAISONS = document.getElementById("compliance-reasons-list");
  var BTN_REST = document.getElementById("btn-restore-mode");
  var BADGE_PROBE = document.getElementById("probe-live-badge");

  FN_VERROUILLER_BOUTONS(JOB_ACTIF);

  if (BADGE_PROBE)
  {
    if (PROBE_ACTIF)
    {
      BADGE_PROBE.textContent = (
        "Verification en cours (" + (DONNEES.probe_status.elapsed_sec || 0) + "s)"
      );
      BADGE_PROBE.classList.remove("hidden");
    }
    else
    {
      BADGE_PROBE.classList.add("hidden");
    }
  }

  if (JOB_ACTIF)
  {
    FN_PASTILLE("compliance-badge", "ACTION EN COURS", "pill-info");
    if (BOX_ALERTE)
    {
      BOX_ALERTE.classList.add("hidden");
    }
  }
  else if (CONFORMITE.maintenance_active)
  {
    FN_PASTILLE("compliance-badge", "SAUVEGARDE EN COURS", "pill-info");
    if (BOX_ALERTE)
    {
      BOX_ALERTE.classList.add("hidden");
    }
  }
  else if (CONFORMITE.compliant)
  {
    FN_PASTILLE("compliance-badge", "ETAT CONFORME AU MODE", "pill-ok");
    if (BOX_ALERTE)
    {
      BOX_ALERTE.classList.add("hidden");
    }
  }
  else
  {
    FN_PASTILLE("compliance-badge", "ETAT NON CONFORME", "pill-danger");
    if (UL_RAISONS)
    {
      UL_RAISONS.innerHTML = "";
      var RAISONS = CONFORMITE.reasons || [];
      for (var R = 0; R < RAISONS.length; R++)
      {
        var LI = document.createElement("li");
        LI.textContent = RAISONS[R];
        UL_RAISONS.appendChild(LI);
      }
    }
    if (BTN_REST)
    {
      BTN_REST.textContent = (
        "Remettre en conformite (" + MODE_ACTIF.toUpperCase() + ")"
      );
    }
    if (BOX_ALERTE)
    {
      BOX_ALERTE.classList.remove("hidden");
    }
  }

  FN_TEXTE("sum-nodes", RESUME_MODE.nodes_policy);
  FN_TEXTE("sum-guests", RESUME_MODE.guests_policy);
  FN_TEXTE("sum-repl", RESUME_MODE.replication_policy);
  FN_TEXTE("sum-ha", RESUME_MODE.ha_policy);
  FN_TEXTE("sum-idle", RESUME_MODE.auto_off_policy);

  var BOUTONS_MODE = document.querySelectorAll(".btn-mode[data-mode]");
  for (var I = 0; I < BOUTONS_MODE.length; I++)
  {
    var BTN = BOUTONS_MODE[I];
    if (BTN.getAttribute("data-mode") === MODE_ACTIF)
    {
      BTN.classList.add("active-mode");
    }
    else
    {
      BTN.classList.remove("active-mode");
    }
  }

  FN_TEXTE(
    "st-quorum-full",
    (QUORUM.quorate ? "Quorum OK" : "SANS QUORUM")
    + " | /etc/pve: " + (QUORUM.pmxcfs_writable ? "RW" : "RO")
    + " | Votes: " + (QUORUM.total_votes || 0) + "/" + (QUORUM.quorum_needed || 2)
  );
  FN_TEXTE(
    "st-qdevice",
    REACH.qnetd_pi_active
      ? "En ligne (Votes: " + (QUORUM.qdevice_votes || 0) + ")"
      : "Hors-ligne (Votes: 0)"
  );
  var CEPH = CLUSTER.ceph || {};
  if (!CEPH.enabled)
  {
    FN_TEXTE("st-ceph", "Désactivé dans ceph.yml");
  }
  else if (CEPH.running)
  {
    FN_TEXTE(
      "st-ceph",
      CEPH.health + " | OSD: " + (CEPH.up_osds || 0) + "/" + (CEPH.num_osds || 0)
      + " | Invités sur Ceph: " + (CEPH.guests_on_ceph_count || 0)
    );
  }
  else
  {
    FN_TEXTE(
      "st-ceph",
      "Arrêté (Veille) | Invités sur Ceph: " + (CEPH.guests_on_ceph_count || 0)
    );
  }

  FN_TEXTE("blk-ha", (HA.blocking_reasons || []).join(" | ") || "Aucun (Watchdogs en standby)");
  FN_TEXTE("blk-guests", (GUESTS.blocking_reasons || []).join(" | ") || "Aucun");

  var P1 = NOEUDS.pve1 || {};
  var ACT_1 = ACT.pve1 || {};
  FN_PASTILLE("badge-pve1", P1.online ? "ALLUMÉ" : "ÉTEINT", P1.online ? "pill-ok" : "pill-danger");
  FN_TEXTE("info-pve1", (P1.ip || "--") + " (SSH: " + P1.ssh + " | API: " + P1.api + ")");
  FN_TEXTE("lrm-pve1", HA.lrm_pve1_status);
  FN_TEXTE(
    "vm-up-pve1",
    (GUESTS.running_guests_pve1 || 0) + " actif(s) | Uptime: "
    + FN_FORMATER_DUREE(ACT_1.uptime_seconds)
  );
  FN_TEXTE("blk-idle-pve1", (ACT_1.idle_blockers || []).join(" | ") || "Prêt pour extinction auto");

  var P2 = NOEUDS.pve2 || {};
  var ACT_2 = ACT.pve2 || {};
  FN_PASTILLE("badge-pve2", P2.online ? "ALLUMÉ" : "ÉTEINT", P2.online ? "pill-ok" : "pill-danger");
  FN_TEXTE("info-pve2", (P2.ip || "--") + " (SSH: " + P2.ssh + " | API: " + P2.api + ")");
  FN_TEXTE("lrm-pve2", HA.lrm_pve2_status);
  FN_TEXTE(
    "vm-up-pve2",
    (GUESTS.running_guests_pve2 || 0) + " actif(s) | Uptime: "
    + FN_FORMATER_DUREE(ACT_2.uptime_seconds)
  );
  FN_TEXTE("blk-idle-pve2", (ACT_2.idle_blockers || []).join(" | ") || "Prêt pour extinction auto");

  FN_AFFICHER_CT_WEB(CLUSTER.web_guests || []);
  FN_AFFICHER_REPLI_ET_BACKUPS(REPL, BACKUPS);
  FN_AFFICHER_BACKUPS_EXTERNES(CLUSTER.external_backups || {});
  FN_AFFICHER_TABLEAU_INVITES(GUESTS.guests || []);
  FN_GERER_ETAT_JOB(DONNEES.job || {});
}

// @description Gere le bandeau d'execution et la fin d'action
// @arg $1 object Objet job renvoye par le backend
// @return void
// @example
//   FN_GERER_ETAT_JOB(DONNEES.job);
function FN_GERER_ETAT_JOB(ETAT_JOB)
{
  var BANDEAU = document.getElementById("job-banner");
  var DIV_LIEN = document.getElementById("pending-web-open");
  var BTN_STOP = document.getElementById("btn-stop-job");
  var LIEN_WEB = document.getElementById("pending-web-link");

  if (ETAT_JOB.running)
  {
    JOB_EN_COURS = true;
    if (BANDEAU)
    {
      BANDEAU.classList.remove("hidden");
    }
    if (BTN_STOP) { BTN_STOP.classList.remove("hidden"); }
    FN_TEXTE("job-label", ETAT_JOB.label || "Opération en cours...");
    FN_TEXTE("job-elapsed", "(" + (ETAT_JOB.elapsed_sec || 0) + "s)");
    FN_PASTILLE("log-status-badge", "EN COURS", "pill-info");
    FN_CHARGER_LOGS();
    return;
  }

  if (BTN_STOP) { BTN_STOP.classList.add("hidden"); }

  if (JOB_EN_COURS)
  {
    JOB_EN_COURS = false;
    FN_CHARGER_LOGS();
  }

  if (ETAT_JOB.exit_code === 0 && URL_ATTENTE_OUVERTURE !== "")
  {
    var CIBLE = URL_ATTENTE_OUVERTURE;
    URL_ATTENTE_OUVERTURE = "";
    if (DIV_LIEN && LIEN_WEB)
    {
      LIEN_WEB.href = CIBLE;
      DIV_LIEN.classList.remove("hidden");
    }
    window.open(CIBLE, "_blank", "noopener");
  }
  else if (BANDEAU && URL_ATTENTE_OUVERTURE === "")
  {
    BANDEAU.classList.add("hidden");
  }

  if (ETAT_JOB.action && ETAT_JOB.action !== "none")
  {
    if (ETAT_JOB.exit_code === 0)
    {
      FN_PASTILLE("log-status-badge", "TERMINÉ (OK)", "pill-ok");
    }
    else
    {
      FN_PASTILLE(
        "log-status-badge",
        "ÉCHEC (Code " + ETAT_JOB.exit_code + ")",
        "pill-danger"
      );
    }
  }
}

// @description Interroge /api/status
// @noargs
// @return void
// @example
//   FN_CHARGER_STATUT();
function FN_CHARGER_STATUT()
{
  fetch("/api/status")
    .then(function(REP) { return REP.json(); })
    .then(function(DONNEES)
    {
      if (DONNEES && DONNEES.ok)
      {
        FN_METTRE_A_JOUR_UI(DONNEES);
      }
    })
    .catch(function()
    {
      FN_PASTILLE("active-mode-badge", "SERVEUR INJOIGNABLE", "pill-danger");
    });
}

// @description Interroge /api/logs et met a jour la console
// @noargs
// @return void
// @example
//   FN_CHARGER_LOGS();
function FN_CHARGER_LOGS()
{
  fetch("/api/logs")
    .then(function(REP) { return REP.json(); })
    .then(function(DONNEES)
    {
      if (DONNEES && DONNEES.log !== undefined)
      {
        DERNIER_LOG_BRUT = DONNEES.log || "";
        FN_RENDRE_LOG(DERNIER_LOG_BRUT);
      }
    })
    .catch(function() {});
}

// @description Envoie une action POST /api/action
// @arg $1 object Charge utile JSON
// @return void
// @example
//   FN_ENVOYER_ACTION({action: "probe"});
function FN_ENVOYER_ACTION(CHARGE_JSON)
{
  fetch("/api/action", {
    method: "POST",
    headers: {"Content-Type": "application/json"},
    body: JSON.stringify(CHARGE_JSON)
  })
    .then(function(REP) { return REP.json(); })
    .then(function(DONNEES)
    {
      if (!DONNEES.ok && DONNEES.error)
      {
        alert(DONNEES.error);
      }
      else if (DONNEES.ok && DONNEES.message)
      {
        alert(DONNEES.message);
      }
      FN_CHARGER_STATUT();
      FN_CHARGER_LOGS();
    })
    .catch(function(ERR)
    {
      alert("Erreur réseau : " + ERR);
    });
}


// -------------------------------------------------------------------------- //
// Traitement principal                                                       //
// -------------------------------------------------------------------------- //

document.addEventListener("DOMContentLoaded", function()
{
  document.getElementById("btn-probe").addEventListener("click", function()
  {
    FN_ENVOYER_ACTION({action: "probe"});
  });

  document.getElementById("btn-unlock").addEventListener("click", function()
  {
    FN_ENVOYER_ACTION({action: "clear_locks"});
  });

  var BTN_STOP_EL = document.getElementById("btn-stop-job");
  if (BTN_STOP_EL)
  {
    BTN_STOP_EL.addEventListener("click", function()
    {
      if (confirm("Interrompre immediatement le job en cours (SIGTERM) ?"))
      {
        FN_ENVOYER_ACTION({action: "stop_job"});
      }
    });
  }

  document.getElementById("btn-daily-maint").addEventListener("click", function()
  {
    FN_ENVOYER_ACTION({action: "daily_maintenance", force: true});
  });

  document.getElementById("opt-log-simple").addEventListener("change", function()
  {
    FN_RENDRE_LOG(DERNIER_LOG_BRUT);
  });

  var BOUTONS_MODE = document.querySelectorAll(".btn-mode[data-mode]");
  for (var I = 0; I < BOUTONS_MODE.length; I++)
  {
    (function(BOUTON)
    {
      BOUTON.addEventListener("click", function()
      {
        var CIBLE = BOUTON.getAttribute("data-mode");
        var KEEP = document.getElementById("opt-keep-running").checked;
        var ALLOW_Q = document.getElementById("opt-allow-quorum").checked;
        var FORCE = document.getElementById("opt-force-mode").checked;

        FN_ENVOYER_ACTION({
          action: "switch_mode",
          mode: CIBLE,
          keep_running: KEEP,
          allow_quorum_loss: ALLOW_Q,
          force: FORCE
        });
      });
    })(BOUTONS_MODE[I]);
  }

  var BTN_RESTORE = document.getElementById("btn-restore-mode");
  if (BTN_RESTORE)
  {
    BTN_RESTORE.addEventListener("click", function()
    {
      if (!MODE_COURANT_MEMOIRE || MODE_COURANT_MEMOIRE === "unknown")
      {
        return;
      }
      var KEEP = document.getElementById("opt-keep-running").checked;
      var ALLOW_Q = document.getElementById("opt-allow-quorum").checked;
      var FORCE = document.getElementById("opt-force-mode").checked;
      FN_ENVOYER_ACTION({
        action: "switch_mode",
        mode: MODE_COURANT_MEMOIRE,
        keep_running: KEEP,
        allow_quorum_loss: ALLOW_Q,
        force: FORCE
      });
    });
  }

  document.getElementById("btn-wake-pve1").addEventListener("click", function()
  {
    FN_ENVOYER_ACTION({action: "wake_node", node: "pve1"});
  });

  document.getElementById("btn-wake-pve2").addEventListener("click", function()
  {
    FN_ENVOYER_ACTION({action: "wake_node", node: "pve2"});
  });

  document.getElementById("btn-wake-all").addEventListener("click", function()
  {
    FN_ENVOYER_ACTION({action: "wake_node", node: "all"});
  });

  document.getElementById("btn-off-pve1").addEventListener("click", function()
  {
    var STOP_G = document.getElementById("opt-stop-guests").checked;
    var ALLOW_Q = document.getElementById("opt-allow-quorum").checked;
    FN_ENVOYER_ACTION({
      action: "shutdown_node",
      node: "pve1",
      stop_guests: STOP_G,
      allow_quorum_loss: ALLOW_Q
    });
  });

  document.getElementById("btn-off-pve2").addEventListener("click", function()
  {
    var STOP_G = document.getElementById("opt-stop-guests").checked;
    var ALLOW_Q = document.getElementById("opt-allow-quorum").checked;
    FN_ENVOYER_ACTION({
      action: "shutdown_node",
      node: "pve2",
      stop_guests: STOP_G,
      allow_quorum_loss: ALLOW_Q
    });
  });

  FN_CHARGER_STATUT();
  FN_CHARGER_LOGS();

  TIMER_POLL = setInterval(function()
  {
    FN_CHARGER_STATUT();
  }, 2000);
});

// -------------------------------------------------------------------------- //
//                                    FIN                                     //
// -------------------------------------------------------------------------- //
