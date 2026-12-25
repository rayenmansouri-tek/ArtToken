// SPDX-License-Identifier: MIT
pragma solidity 0.8.20;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title ArtToken, version sécurisée
/// @notice Mêmes fonctionnalités métier que ArtToken_vulnerable.sol.
///         Chaque correction est repérée par [Fx], x étant le numéro de la fiche d'audit.
contract ArtTokenSecurise is ReentrancyGuard {
    struct Oeuvre {
        address createur;
        address proprietaire;
        string uriMetadonnees;
        uint prixVente;
        uint redevancePourcent;
        bool estEnVente;
        bool estEnEnchere;
    }

    struct Enchere {
        uint montantMax;
        address plusEncherisseur;
        uint dateFin;
        uint prixReserve;
        bool cloturee;
    }

    // [F9] Plafonds : frais + redevance <= 30 %, la part du vendeur reste donc >= 70 %.
    uint public constant FRAIS_MAX_POURCENT = 10;
    uint public constant REDEVANCE_MAX_POURCENT = 20;
    // [F14] Durée d'enchère bornée.
    uint public constant DUREE_MIN_HEURES = 1;
    uint public constant DUREE_MAX_HEURES = 720; // 30 jours
    // [F16] À partir de 100 wei, 1 % vaut au moins 1 wei : les frais ne s'arrondissent plus à zéro.
    uint public constant PRIX_MINIMUM = 100;
    // [F10] Gaz maximal transmis au destinataire d'un paiement.
    uint private constant GAZ_PAIEMENT = 50_000;

    address public proprietairePlateforme;
    address public proprietaireEnAttente; // [F6]
    uint public fraisPlateformePourcent = 5;
    uint public prochainId = 1;
    uint public fraisCollectes; // [F8] seuls fonds que l'administrateur peut retirer

    mapping(uint => Oeuvre) public oeuvres;
    mapping(uint => Enchere) public encheres;
    mapping(uint => address[]) public historiquesProprietaires;
    mapping(address => uint) public credits; // [F10] paiements refusés, à retirer soi-même

    event OeuvreCreee(uint indexed idOeuvre, address indexed createur, string uri);
    event MiseEnVente(uint indexed idOeuvre, uint prix);
    event VenteAnnulee(uint indexed idOeuvre);
    event AchatEffectue(uint indexed idOeuvre, address indexed acheteur, uint montant);
    event EnchereLancee(uint indexed idOeuvre, uint dateFin, uint prixReserve);
    event NouvelleOffre(uint indexed idOeuvre, address indexed encherisseur, uint montant);
    event EnchereTerminee(uint indexed idOeuvre, address indexed gagnant, uint montant);
    event EnchereSansGagnant(uint indexed idOeuvre);
    event RedevanceVersee(uint indexed idOeuvre, address indexed createur, uint montant);
    // [F17] Toute action sensible laisse désormais une trace.
    event OeuvreTransferee(uint indexed idOeuvre, address indexed ancien, address indexed nouveau);
    event FraisModifies(uint ancien, uint nouveau);
    event TransfertPlateformePropose(address indexed actuel, address indexed propose);
    event ProprietairePlateformeModifie(address indexed ancien, address indexed nouveau);
    event FondsPlateformeRetires(address indexed vers, uint montant);
    event PaiementCredite(address indexed beneficiaire, uint montant);
    event CreditRetire(address indexed beneficiaire, uint montant);

    // [F1][F4] Une œuvre inexistante a pour propriétaire address(0) : elle est aussi rejetée ici.
    modifier seulProprietaireOeuvre(uint idOeuvre) {
        require(oeuvres[idOeuvre].proprietaire == msg.sender, "Pas proprietaire");
        _;
    }

    // [F5][F6][F7]
    modifier seulAdmin() {
        require(msg.sender == proprietairePlateforme, "Pas administrateur");
        _;
    }

    constructor() {
        proprietairePlateforme = msg.sender;
    }

    // ============================ CRÉATION ============================

    function creerOeuvre(string memory uri, uint redevancePourcent) external returns (uint) {
        require(redevancePourcent <= REDEVANCE_MAX_POURCENT, "Redevance trop elevee"); // [F9]
        uint id = prochainId++;
        oeuvres[id] = Oeuvre({
            createur: msg.sender,
            proprietaire: msg.sender,
            uriMetadonnees: uri,
            prixVente: 0,
            redevancePourcent: redevancePourcent,
            estEnVente: false,
            estEnEnchere: false
        });
        historiquesProprietaires[id].push(msg.sender);
        emit OeuvreCreee(id, msg.sender, uri);
        return id;
    }

    // ======================== VENTE À PRIX FIXE ========================

    function mettreEnVente(uint idOeuvre, uint prix) external seulProprietaireOeuvre(idOeuvre) /* [F1] */ {
        Oeuvre storage oeuvre = oeuvres[idOeuvre];
        require(!oeuvre.estEnEnchere, "Enchere active"); // [F11]
        require(prix >= PRIX_MINIMUM, "Prix trop bas"); // [F14][F16]
        oeuvre.prixVente = prix;
        oeuvre.estEnVente = true;
        emit MiseEnVente(idOeuvre, prix);
    }

    /// @notice Permet de retirer une œuvre de la vente, par exemple pour la mettre aux enchères.
    function annulerVente(uint idOeuvre) external seulProprietaireOeuvre(idOeuvre) {
        require(oeuvres[idOeuvre].estEnVente, "Oeuvre pas en vente");
        _retirerDeLaVente(oeuvres[idOeuvre]);
        emit VenteAnnulee(idOeuvre);
    }

    function acheterOeuvre(uint idOeuvre) external payable nonReentrant /* [F2] */ {
        Oeuvre storage oeuvre = oeuvres[idOeuvre];
        address vendeur = oeuvre.proprietaire;
        // 1. Vérifications
        require(oeuvre.estEnVente, "Oeuvre pas en vente");
        require(msg.value == oeuvre.prixVente, "Montant incorrect");
        require(msg.sender != vendeur, "Deja proprietaire"); // [F13]

        // 2. Effets : tout l'état est à jour AVANT le moindre paiement [F2]
        _retirerDeLaVente(oeuvre);
        _changerProprietaire(idOeuvre, oeuvre, msg.sender);
        emit AchatEffectue(idOeuvre, msg.sender, msg.value);

        // 3. Interactions : le vendeur est payé, et non l'acheteur [F3]
        _repartir(idOeuvre, vendeur, oeuvre.createur, oeuvre.redevancePourcent, msg.value);
    }

    // ============================ ENCHÈRES ============================

    function lancerEnchere(uint idOeuvre, uint prixReserve, uint dureeHeures)
        external
        seulProprietaireOeuvre(idOeuvre)
    {
        Oeuvre storage oeuvre = oeuvres[idOeuvre];
        require(!oeuvre.estEnVente && !oeuvre.estEnEnchere, "Deja en vente");
        require(prixReserve >= PRIX_MINIMUM, "Prix trop bas"); // [F14][F16]
        require(dureeHeures >= DUREE_MIN_HEURES && dureeHeures <= DUREE_MAX_HEURES, "Duree invalide"); // [F14]

        oeuvre.estEnEnchere = true;
        uint dateFin = block.timestamp + dureeHeures * 1 hours;
        encheres[idOeuvre] = Enchere({
            montantMax: 0,
            plusEncherisseur: address(0),
            dateFin: dateFin,
            prixReserve: prixReserve,
            cloturee: false
        });
        emit EnchereLancee(idOeuvre, dateFin, prixReserve);
    }

    function placerOffre(uint idOeuvre) external payable nonReentrant /* [F2] */ {
        Enchere storage enchere = encheres[idOeuvre];
        require(oeuvres[idOeuvre].estEnEnchere, "Pas d'enchere"); // [F15]
        require(block.timestamp < enchere.dateFin, "Enchere terminee");
        require(msg.value > enchere.montantMax, "Enchere insuffisante");
        require(msg.sender != oeuvres[idOeuvre].proprietaire, "Auto-enchere interdite"); // [F13]

        address ancien = enchere.plusEncherisseur;
        uint aRembourser = enchere.montantMax;
        enchere.montantMax = msg.value;
        enchere.plusEncherisseur = msg.sender;
        emit NouvelleOffre(idOeuvre, msg.sender, msg.value);

        _payer(ancien, aRembourser); // [F2] après la mise à jour, [F10] sans pouvoir bloquer
    }

    /// @notice Ouvert à tous, pour qu'une enchère finie puisse toujours être soldée.
    function cloturerEnchere(uint idOeuvre) external nonReentrant /* [F2] */ {
        Enchere storage enchere = encheres[idOeuvre];
        Oeuvre storage oeuvre = oeuvres[idOeuvre];
        require(oeuvre.estEnEnchere, "Pas d'enchere"); // [F15]
        require(block.timestamp >= enchere.dateFin, "Enchere en cours");

        enchere.cloturee = true;
        oeuvre.estEnEnchere = false;
        address meilleur = enchere.plusEncherisseur;
        uint montant = enchere.montantMax;

        if (meilleur != address(0) && montant >= enchere.prixReserve) {
            address vendeur = oeuvre.proprietaire;
            _changerProprietaire(idOeuvre, oeuvre, meilleur);
            emit EnchereTerminee(idOeuvre, meilleur, montant);
            _repartir(idOeuvre, vendeur, oeuvre.createur, oeuvre.redevancePourcent, montant);
        } else {
            emit EnchereSansGagnant(idOeuvre);
            _payer(meilleur, montant);
        }
    }

    // ============================ TRANSFERT ============================

    function transfererOeuvre(uint idOeuvre, address nouveauProprietaire)
        external
        seulProprietaireOeuvre(idOeuvre) // [F4]
    {
        Oeuvre storage oeuvre = oeuvres[idOeuvre];
        require(!oeuvre.estEnEnchere, "Enchere active"); // [F12]
        require(nouveauProprietaire != address(0), "Adresse invalide"); // [F14]
        require(nouveauProprietaire != msg.sender, "Deja proprietaire");
        _retirerDeLaVente(oeuvre);
        _changerProprietaire(idOeuvre, oeuvre, nouveauProprietaire);
    }

    // ========================= ADMINISTRATION =========================

    function modifierFrais(uint nouveauFraisPourcent) external seulAdmin /* [F5] */ {
        require(nouveauFraisPourcent <= FRAIS_MAX_POURCENT, "Frais trop eleves"); // [F9]
        emit FraisModifies(fraisPlateformePourcent, nouveauFraisPourcent);
        fraisPlateformePourcent = nouveauFraisPourcent;
    }

    /// @notice Étape 1 sur 2 : l'administrateur propose un successeur. [F6]
    function modifierProprietaire(address nouveauProprietaire) external seulAdmin {
        require(nouveauProprietaire != address(0), "Adresse invalide");
        proprietaireEnAttente = nouveauProprietaire;
        emit TransfertPlateformePropose(msg.sender, nouveauProprietaire);
    }

    /// @notice Étape 2 sur 2 : le successeur accepte, ce qui prouve que l'adresse est la bonne. [F6]
    function accepterPropriete() external {
        require(msg.sender == proprietaireEnAttente, "Pas le proprietaire propose");
        emit ProprietairePlateformeModifie(proprietairePlateforme, msg.sender);
        proprietairePlateforme = msg.sender;
        proprietaireEnAttente = address(0);
    }

    function retirerFondsPlateforme() external seulAdmin /* [F7] */ nonReentrant {
        uint montant = fraisCollectes; // [F8] et non address(this).balance
        require(montant > 0, "Aucun fonds");
        fraisCollectes = 0;
        emit FondsPlateformeRetires(msg.sender, montant);
        (bool ok,) = payable(msg.sender).call{value: montant}("");
        require(ok, "Echec du paiement");
    }

    // =========================== PAIEMENTS ===========================

    /// @notice Récupère un paiement que l'adresse n'avait pas pu recevoir. [F10]
    function retirerCredit(address payable destination) external nonReentrant {
        require(destination != address(0), "Adresse invalide");
        uint montant = credits[msg.sender];
        require(montant > 0, "Aucun credit");
        credits[msg.sender] = 0;
        emit CreditRetire(msg.sender, montant);
        (bool ok,) = destination.call{value: montant}("");
        require(ok, "Echec du paiement");
    }

    function nombreProprietaires(uint idOeuvre) external view returns (uint) {
        return historiquesProprietaires[idOeuvre].length;
    }

    // Partage un prix de vente. Le reste d'arrondi va au vendeur : la somme des parts vaut exactement `montant`.
    function _repartir(uint idOeuvre, address vendeur, address createur, uint redevancePourcent, uint montant)
        private
    {
        uint frais = (montant * fraisPlateformePourcent) / 100;
        uint redevance = (montant * redevancePourcent) / 100;
        fraisCollectes += frais; // [F8]
        emit RedevanceVersee(idOeuvre, createur, redevance);
        _payer(createur, redevance);
        _payer(vendeur, montant - frais - redevance);
    }

    // [F10] Paiement direct ; en cas d'échec la somme est créditée au lieu d'annuler toute la transaction.
    function _payer(address beneficiaire, uint montant) private {
        if (montant == 0) return;
        (bool ok,) = payable(beneficiaire).call{value: montant, gas: GAZ_PAIEMENT}("");
        if (!ok) {
            credits[beneficiaire] += montant;
            emit PaiementCredite(beneficiaire, montant);
        }
    }

    function _changerProprietaire(uint idOeuvre, Oeuvre storage oeuvre, address nouveau) private {
        emit OeuvreTransferee(idOeuvre, oeuvre.proprietaire, nouveau);
        oeuvre.proprietaire = nouveau;
        historiquesProprietaires[idOeuvre].push(nouveau);
    }

    function _retirerDeLaVente(Oeuvre storage oeuvre) private {
        oeuvre.estEnVente = false;
        oeuvre.prixVente = 0;
    }

    // [F8] Pas de receive() : un envoi direct d'Ether, qui n'appartiendrait à personne, est refusé.
}
