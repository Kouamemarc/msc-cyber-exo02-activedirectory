# Exercice 02 — Active Directory : déploiement et peuplement par PowerShell

Test d'admission MSc Cyber — La Plateforme (campus de Lille)
Auteur : Marc BOHOUSSOU

---

## 1. Objectif

Sur un Windows Server fraîchement installé, créer l'annuaire Active Directory
`laplateforme.io` puis le peupler intégralement en PowerShell depuis un
fichier CSV : utilisateurs, groupes, appartenances multiples, mot de passe
initial `Azerty_2025!` avec changement forcé à la première connexion.

## 2. Environnement

La machine de travail est un poste Windows en architecture **ARM64**, sur
lequel aucun hyperviseur ne permet d'exécuter une machine virtuelle x64. Le
serveur a donc été déployé dans le cloud.

| Élément | Valeur |
|---------|--------|
| Fournisseur | Microsoft Azure |
| Machine virtuelle | `srv-ad01` — Standard D2s_v3 (2 vCPU, 8 Gio) |
| Système | Windows Server 2025 Datacenter (x64, Gen2) |
| Groupe de ressources | `rg-msc-cyber` |
| Accès | RDP (3389) |

Ce choix est plus proche d'un déploiement réel qu'une VM locale : le
contrôleur de domaine tourne sur une infrastructure distante, administrée à
distance, ce qui correspond au mode de travail courant en entreprise.

### Remarque sur l'adressage

Un contrôleur de domaine doit disposer d'une adresse IP stable, puisqu'il est
le serveur DNS de référence de son domaine. Sur une VM Azure, l'adresse privée
est distribuée par DHCP mais **réservée à la carte réseau pour toute la durée
de vie de la VM** : elle est donc stable de fait. Azure recommande de
conserver ce DHCP plutôt que de figer l'adresse dans le système
d'exploitation, ce qui désynchroniserait la VM de son plan de contrôle.
L'avertissement émis par `Install-ADDSForest` à ce sujet est donc attendu et
sans conséquence ici.

## 3. Analyse du fichier CSV

Le CSV fourni comporte huit colonnes : `nom`, `prénom`, puis `groupe1` à
`groupe6`. Cette structure « étalée » traduit l'appartenance multiple : un
utilisateur peut figurer dans jusqu'à six groupes, et la plupart des colonnes
sont vides.

Après dépouillement :

| | |
|---|---|
| Utilisateurs | **17** |
| Groupes distincts | **16** |
| Utilisateurs dans plus d'un groupe | **15** |
| Maximum d'appartenances | **6** (THILLOT Marc) |

Trois points appellent un traitement particulier :

**Les colonnes vides.** Elles ne doivent pas produire de groupe fantôme. Le
script filtre les valeurs nulles ou composées uniquement d'espaces avant
d'agréger.

**Les accents et les espaces dans les noms de groupes.** `Médical`,
`Hébergement`, `Maîtresse de Maison`, `cadre de santé`. Le nom d'affichage de
l'objet conserve l'orthographe exacte du CSV, mais le `samAccountName` — qui
sert d'identifiant technique — est translittéré en ASCII (`Medical`,
`Maitresse-de-Maison`). Un identifiant accentué provoque des problèmes
d'encodage avec les outils en ligne de commande et les clients non-Windows.

**La limite de 20 caractères du `samAccountName`.** Héritée de la
compatibilité NetBIOS, elle s'applique aux utilisateurs comme aux groupes.
Deux comptes s'en approchent : `marcelline.alexandre` (20 caractères, à la
limite exacte) et `ophylanadra.malaure` (19). Le script tronque le prénom
plutôt que le nom de famille, plus discriminant. Après génération, **aucune
collision d'identifiant** n'est constatée sur les 17 comptes.

## 4. Choix techniques

### Arborescence d'unités d'organisation

Les objets ne sont pas créés dans le conteneur par défaut `CN=Users`. Ce
conteneur n'est pas une unité d'organisation et **ne peut donc pas recevoir de
stratégie de groupe**. Une arborescence dédiée a été créée :

```
DC=laplateforme,DC=io
└── OU=LaPlateforme
    ├── OU=Utilisateurs      (17 comptes)
    └── OU=Groupes           (16 groupes de sécurité)
```

Elle permet d'appliquer des GPO ciblées et de déléguer l'administration à un
périmètre restreint. Les OU sont créées avec
`-ProtectedFromAccidentalDeletion` : leur suppression exige de lever
explicitement la protection.

### Portée des groupes

Les groupes sont créés en **Global / Security**, le choix standard pour des
groupes métier internes à un domaine unique. Un groupe de distribution ne
permettrait pas d'attribuer de droits ; une portée universelle n'a d'intérêt
qu'en forêt multi-domaines.

### Idempotence

Chaque objet est recherché avant d'être créé, et l'appartenance à un groupe
est vérifiée avant l'ajout — `Add-ADGroupMember` échoue si le membre est déjà
présent. Le script peut donc être **relancé sans effet de bord**, ce qui est
indispensable : une exécution interrompue à mi-parcours se reprend sans
nettoyage préalable.

### Encodage

`Import-Csv` est appelé avec `-Encoding UTF8`. Sans ce paramètre, PowerShell
lit le fichier dans la page de codes ANSI de la machine et les accents
deviennent des caractères parasites (`Médical`), ce qui se propage jusque
dans les noms d'objets de l'annuaire.

### Sur le mot de passe

L'énoncé impose `Azerty_2025!` pour tous les comptes. Cette valeur est
paramétrable dans le script plutôt que codée en dur au milieu du traitement.

Il faut relever que cette pratique — un même mot de passe connu pour
l'ensemble des comptes d'une organisation — est **un défaut de sécurité
majeur** dans un contexte réel : toute personne ayant connaissance de la
convention peut se connecter sur n'importe quel compte n'ayant pas encore été
activé. Le changement forcé à la première connexion en limite la fenêtre
d'exposition, sans la refermer. En production, on générerait un mot de passe
aléatoire par compte, transmis hors bande, ou l'on s'appuierait sur un
mécanisme d'auto-inscription.

Le paramètre `-ChangePasswordAtLogon $true` se traduit dans l'annuaire par
l'attribut `pwdLastSet = 0`, ce que la vérification contrôle explicitement.

## 5. Contenu du dépôt

```
exo02-activedirectory/
├── README.md
├── utilisateurs.csv                    # source, encodée en UTF-8
├── scripts/
│   ├── 01-Install-ADDS.ps1             # rôle AD DS + promotion en DC
│   ├── 02-Import-Utilisateurs.ps1      # OU, groupes, comptes, appartenances
│   └── 03-Verification.ps1             # contrôles et preuves
└── captures/
    └── ...
```

## 6. Mise en œuvre

Sur le serveur, en **PowerShell élevé** :

```powershell
# 1. Installation du rôle et promotion (le serveur redémarre)
.\01-Install-ADDS.ps1

# 2. Après redémarrage et reconnexion : peuplement de l'annuaire
.\02-Import-Utilisateurs.ps1 -CsvPath ..\utilisateurs.csv

# 3. Vérifications
.\03-Verification.ps1
```

Si l'exécution des scripts est bloquée par la stratégie par défaut :

```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
```

La portée `Process` limite la levée à la session en cours : la stratégie de la
machine n'est pas modifiée durablement.

## 7. Plan de vérification

| Contrôle | Commande | Attendu |
|----------|----------|---------|
| Domaine créé | `Get-ADDomain` | `laplateforme.io`, NetBIOS `LAPLATEFORME` |
| Comptes | `Get-ADUser -SearchBase <OU> -Filter *` | 17 comptes activés |
| Groupes | `Get-ADGroup -SearchBase <OU> -Filter *` | 16 groupes de sécurité |
| Multi-groupes | `Get-ADPrincipalGroupMembership marc.thillot` | 6 groupes + Domain Users |
| Mot de passe | `Get-ADUser -Properties pwdLastSet` | `pwdLastSet = 0` sur les 17 |
| Connexion réelle | ouverture de session | invite de changement de mot de passe |

## 8. Résultats obtenus

L'exécution s'est déroulée sans erreur. Chiffres relevés en fin de traitement :

| | |
|---|---|
| Unités d'organisation créées | 3 |
| Groupes de sécurité créés | 16 |
| Comptes utilisateurs créés | 17 |
| Comptes appartenant à plus d'un groupe | 15 |
| Total des appartenances écrites | 42 |

**Contrôle de cohérence.** La somme des effectifs des seize groupes vaut 42,
et la somme de la colonne `NbGroupes` du tableau de synthèse vaut également
42. Les deux totaux sont obtenus par des chemins différents — l'un lu depuis
l'annuaire après écriture, l'autre calculé depuis le CSV avant écriture —
et leur concordance établit qu'aucune appartenance n'a été perdue.

Effectifs par groupe :

| Groupe | Membres | | Groupe | Membres |
|--------|---------|---|--------|---------|
| Cadres | 7 | | ASH | 2 |
| Médical | 7 | | Directeur | 1 |
| Hébergement | 5 | | Psychologue | 1 |
| Administratif | 4 | | Secrétaire | 1 |
| Animation | 4 | | cadre de santé | 1 |
| Technique | 2 | | Comptable | 1 |
| IDE | 2 | | Médecin | 1 |
| As | 2 | | Maîtresse de Maison | 1 |

### Une correction apportée au script de vérification

La première version du contrôle des effectifs affichait une case **vide**
pour les groupes ne comptant qu'un seul membre, au lieu de `1`.

Il ne s'agissait pas d'une anomalie de l'annuaire mais d'un comportement de
PowerShell 5.1 : lorsqu'une commande ne renvoie qu'un seul objet, elle
retourne cet objet et non un tableau d'un élément. La propriété `.Count`,
appelée sur un objet unique, ne renvoie alors rien. La correction consiste à
forcer le résultat en tableau :

```powershell
@{ n='Membres'; e={ @(Get-ADGroupMember $_ -ErrorAction SilentlyContinue).Count } }
```

L'opérateur `@( )` garantit un tableau quel que soit le nombre d'éléments
retournés, y compris zéro. C'est un piège classique de PowerShell, et il
méritait d'être corrigé plutôt que contourné : un compteur qui n'affiche
rien pour la valeur 1 est un compteur faux.

## 9. Captures d'écran

### 9.1 Infrastructure

![VM Azure srv-ad01](captures/cap01-vm-azure.png)

La machine virtuelle `srv-ad01` déployée dans le groupe de ressources
`rg-msc-cyber` : Windows Server 2025 Datacenter, 2 vCPU, 8 Gio, accessible
en RDP sur son adresse IP publique.

### 9.2 Installation du rôle AD DS

![Installation du rôle AD DS](captures/cap02-install-role.png)

Exécution de `01-Install-ADDS.ps1`. Le script commence par relever la
configuration réseau : adresse privée `172.16.0.4`, passerelle
`172.16.0.1`, et serveur DNS `168.63.129.16` — le résolveur interne
d'Azure. Après la promotion, le serveur deviendra son propre DNS et prendra
autorité sur la zone `laplateforme.io`.

L'installation du rôle proprement dite suit, avec sa barre de progression.

![Rôles installés](captures/cap03-roles-installes.png)

Contrôle du résultat : `AD DS`, `DNS` et les outils d'administration
PowerShell sont en état `Installed`. Le rôle DNS n'a pas été demandé
explicitement — il est installé automatiquement par `Install-ADDSForest`,
un contrôleur de domaine ayant besoin d'une zone DNS pour publier ses
enregistrements de service (`_ldap`, `_kerberos`), sans lesquels aucun
client ne pourrait localiser le domaine.

### Avertissements émis pendant la promotion

`Install-ADDSForest` a produit deux avertissements, tous deux attendus :

```
WARNING: This computer has at least one physical network adapter that does
not have static IP address(es) assigned to its IP Properties.

WARNING: A delegation for this DNS server cannot be created because the
authoritative parent zone cannot be found [...] Otherwise, no action is
required.
```

Le premier concerne l'adressage : il est traité en section 2, l'adresse
privée Azure étant réservée à la carte pour la durée de vie de la VM.

Le second signale qu'aucune zone DNS parente ne peut déléguer l'autorité
vers ce serveur — il n'existe pas de zone `.io` interne à laquelle se
rattacher. C'est sans objet pour un domaine strictement interne, ce que le
message reconnaît lui-même en concluant qu'aucune action n'est requise.

### 9.3 La forêt créée

![Get-ADDomain](captures/cap04-get-addomain.png)

`Get-ADDomain` confirme la création : domaine `laplateforme.io`, nom NetBIOS
`LAPLATEFORME`, niveau fonctionnel `Windows2016Domain`, nom distinctif
`DC=laplateforme,DC=io`.

Un détail vaut d'être noté : avant la promotion, cette même commande
renvoyait `The term 'Get-ADDomain' is not recognized`. Le module PowerShell
`ActiveDirectory` n'est disponible qu'une fois le rôle installé — son
apparition est en soi un indicateur du succès de l'opération.

### 9.4 Exécution du script d'import

![Création des groupes](captures/cap05-import-groupes.png)

Création des trois unités d'organisation, puis des seize groupes. La colonne
de droite affiche le `samAccountName` retenu pour chacun : on y lit la
translittération à l'œuvre, `Hébergement` devenant `Hebergement` et
`Maîtresse de Maison` devenant `Maitresse-de-Maison`, tandis que le nom
affiché conserve l'orthographe exacte du CSV.

![Création des utilisateurs](captures/cap06-import-utilisateurs.png)

Création des comptes. Chaque utilisateur est suivi, en retrait, de ses
ajouts aux groupes — la structure de la sortie rend l'appartenance multiple
immédiatement lisible. `marc.thillot` y apparaît avec ses six affectations
successives.

![Synthèse du script](captures/cap07-synthese.png)

Le tableau de synthèse récapitule les dix-sept comptes avec leur nombre de
groupes et la liste de ceux-ci, puis les totaux. Il constitue le rapport
d'exécution du script, indépendant des vérifications menées ensuite depuis
l'annuaire.

### 9.5 Vérifications dans l'annuaire

![Get-ADUser](captures/cap08-get-aduser.png)

Les dix-sept comptes sont présents dans l'unité d'organisation
`Utilisateurs` et tous à l'état `Enabled = True`. Un compte créé sans le
paramètre `-Enabled $true` serait désactivé par défaut et ne pourrait pas
ouvrir de session.

![Groupes et effectifs](captures/cap09-groupes-effectifs.png)

Les seize groupes avec leurs effectifs, triés par taille décroissante.
`Cadres` et `Médical` comptent sept membres, tandis que les groupes
correspondant à une fonction unique (`Directeur`, `Médecin`, `Psychologue`)
n'en comptent qu'un.

Le total des effectifs vaut 42, exactement la somme de la colonne
`NbGroupes` du tableau de synthèse. Ces deux nombres sont obtenus par des
chemins indépendants — l'un relu depuis l'annuaire après écriture, l'autre
calculé depuis le CSV avant écriture — et leur concordance établit qu'aucune
appartenance n'a été perdue.

![Appartenance multi-groupes](captures/cap10-multi-groupes.png)

Les groupes de `marc.thillot`, le cas le plus chargé du CSV. La commande en
retourne sept alors que le fichier n'en renseignait que six : le septième est
`Domain Users`, appartenance implicite de tout compte de domaine, qui ne
figure pas dans l'attribut `memberOf`. Sa présence confirme que le compte est
un objet de domaine à part entière.

Le tableau qui suit recense les quinze utilisateurs appartenant à plus d'un
groupe, classés par nombre d'appartenances.

![pwdLastSet](captures/cap11-pwdlastset.png)

L'attribut `pwdLastSet` vaut `0` sur les dix-sept comptes. Cette valeur n'est
pas une date nulle : c'est la convention par laquelle Active Directory
signale qu'un mot de passe doit être changé à la prochaine ouverture de
session. C'est la traduction dans l'annuaire du paramètre
`-ChangePasswordAtLogon $true`.

### 9.6 Vue console

![Console Utilisateurs et ordinateurs Active Directory](captures/cap12-console-dsa.png)

La même réalité vue depuis `dsa.msc` : l'arborescence `laplateforme.io` →
`LaPlateforme` → `Utilisateurs` et `Groupes`. Les objets n'ont volontairement
pas été créés dans le conteneur par défaut `CN=Users`, qui n'étant pas une
unité d'organisation ne peut recevoir aucune stratégie de groupe.

### 9.7 Preuve par l'usage

![Refus d'ouverture de session](captures/cap13-runas-changement-mdp.png)

Vérifier un attribut prouve que le paramètre a été écrit ; cela ne prouve pas
qu'il produit l'effet attendu. Le test suivant lève ce doute :

```
runas /user:LAPLATEFORME\marc.thillot cmd.exe
```

Le mot de passe `Azerty_2025!` est accepté, puis le système répond :

```
1907: The user's password must be changed before signing in.
```

Deux informations dans cette seule ligne : l'authentification a **réussi**
— le mot de passe imposé par l'énoncé est bien celui du compte — et
l'ouverture de session est **refusée** tant que le mot de passe n'a pas été
changé. La contrainte est donc effective, et non simplement déclarée.

Le choix de `runas` mérite d'être expliqué : sur un contrôleur de domaine,
un utilisateur standard ne dispose pas du droit « Permettre l'ouverture de
session locale », réservé par défaut aux administrateurs. Une tentative de
connexion par l'écran d'accueil échouerait donc pour ce motif, sans rien
démontrer de la politique de mot de passe. `runas` sollicite la même
authentification sans exiger ce droit, et isole ainsi la cause du refus.

## 10. Exploitation et coût de l'environnement

La machine virtuelle est **arrêtée (libérée)**: le
laboratoire reste ainsi disponible pour une démonstration en direct si
l'équipe pédagogique le souhaite. À l'état libéré, seul le disque managé
reste facturé, pour quelques centimes par jour ; le calcul, qui représente
l'essentiel du coût, ne l'est plus. La VM se redémarre en une minute et
l'annuaire est retrouvé intact, ses données étant persistées sur le disque.

```powershell
Stop-AzVM   -ResourceGroupName rg-msc-cyber -Name srv-ad01 -Force   # libère
Start-AzVM  -ResourceGroupName rg-msc-cyber -Name srv-ad01          # relance
```

Il faut noter qu'à chaque redémarrage, **l'adresse IP publique change** :
elle est allouée dynamiquement. Une adresse statique serait nécessaire pour
un usage durable, ce qui n'est pas le cas ici.

Une fois le rendu accepté, la suppression du groupe de ressources retirera
en une seule opération la VM, son disque, sa carte réseau, son adresse
publique et son groupe de sécurité réseau — évitant les ressources
orphelines qui continuent d'être facturées :

```powershell
Remove-AzResourceGroup -Name rg-msc-cyber -Force
```

### Sur l'exposition du port RDP

Le port 3389 a été ouvert à l'ensemble d'Internet pour la durée de
l'exercice. C'est acceptable pour un laboratoire temporaire à mot de passe
fort, mais ce ne le serait pas en production : le RDP exposé est l'un des
premiers vecteurs de compromission recherchés par les balayages
automatisés, et un contrôleur de domaine est la cible la plus sensible d'un
système d'information.

Trois mesures s'imposeraient dans un contexte réel : restreindre la règle
entrante à une adresse source unique, passer par **Azure Bastion** qui
supprime l'exposition du port, ou activer l'accès **just-in-time** qui
n'ouvre le port qu'à la demande et pour une durée limitée. L'arrêt de la VM
entre deux sessions réduit d'ailleurs déjà mécaniquement cette fenêtre
d'exposition.