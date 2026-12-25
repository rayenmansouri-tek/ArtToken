// SPDX-License-Identifier: MIT
pragma solidity 0.8.20;

contract ArtToken {
    // Structure d'une œuvre NFT
    struct Oeuvre {
        address createur;
        address proprietaire;
        string uriMetadonnees;
        uint prixVente;
        uint redevancePourcent;
        bool estEnVente;
        bool estEnEnchere;
    }

    // Structure d'une enchère
    struct Enchere {
        uint montantMax;
        address plusEncherisseur;
        uint dateFin;
        uint prixReserve;
        bool cloturee;
    }

    // Propriétés du contrat
    address public proprietairePlateforme;
    uint public fraisPlateformePourcent = 5; // 5% de frais par transaction
    uint public prochainId = 1;

    // Stockage des œuvres et enchères
    mapping(uint => Oeuvre) public oeuvres;
    mapping(uint => Enchere) public encheres;

    // Historique des ventes
    mapping(uint => address[]) public historiquesProprietaires;

    // Événements
    event OeuvreCreee(uint idOeuvre, address createur, string uri);
    event MiseEnVente(uint idOeuvre, uint prix);
    event AchatEffectue(uint idOeuvre, address acheteur, uint montant);
    event EnchereLancee(uint idOeuvre, uint dateFin, uint prixReserve);
    event NouvelleOffre(uint idOeuvre, address encherisseur, uint montant);
    event EnchereTerminee(uint idOeuvre, address gagnant, uint montant);
    event RedevanceVersee(uint idOeuvre, address createur, uint montant);

    constructor() {
        proprietairePlateforme = msg.sender;
    }

    // ==============================================
    // CRÉATION D'UNE ŒUVRE
    // ==============================================

    function creerOeuvre(string memory uri, uint redevancePourcent) external returns (uint) {
        uint id = prochainId;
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
        prochainId++;
        emit OeuvreCreee(id, msg.sender, uri);
        return id;
    }

    // ==============================================
    // VENTE À PRIX FIXE
    // ==============================================

    function mettreEnVente(uint idOeuvre, uint prix) external {
        Oeuvre storage oeuvre = oeuvres[idOeuvre];
        oeuvre.prixVente = prix;
        oeuvre.estEnVente = true;
        emit MiseEnVente(idOeuvre, prix);
    }

    function acheterOeuvre(uint idOeuvre) external payable {
        Oeuvre storage oeuvre = oeuvres[idOeuvre];
        require(oeuvre.estEnVente, "Oeuvre pas en vente");
        require(msg.value == oeuvre.prixVente, "Montant incorrect");

        // Calcul des parts
        uint frais = (msg.value * fraisPlateformePourcent) / 100;
        uint redevance = (msg.value * oeuvre.redevancePourcent) / 100;
        uint auVendeur = msg.value - frais - redevance;

        // Paiements — Ordre non sécurisé
        payable(msg.sender).transfer(auVendeur);
        payable(oeuvre.createur).transfer(redevance);
        payable(proprietairePlateforme).transfer(frais);

        // Transfert de propriété
        oeuvre.proprietaire = msg.sender;
        oeuvre.estEnVente = false;
        historiquesProprietaires[idOeuvre].push(msg.sender);

        emit AchatEffectue(idOeuvre, msg.sender, msg.value);
        emit RedevanceVersee(idOeuvre, oeuvre.createur, redevance);
    }

    // ==============================================
    // SYSTÈME D'ENCHÈRES
    // ==============================================

    function lancerEnchere(uint idOeuvre, uint prixReserve, uint dureeHeures) external {
        Oeuvre storage oeuvre = oeuvres[idOeuvre];
        require(oeuvre.proprietaire == msg.sender, "Pas proprietaire");
        require(!oeuvre.estEnVente && !oeuvre.estEnEnchere, "Deja en vente");

        oeuvre.estEnEnchere = true;
        encheres[idOeuvre] = Enchere({
            montantMax: 0,
            plusEncherisseur: address(0),
            dateFin: block.timestamp + dureeHeures * 1 hours,
            prixReserve: prixReserve,
            cloturee: false
        });

        emit EnchereLancee(idOeuvre, encheres[idOeuvre].dateFin, prixReserve);
    }

    function placerOffre(uint idOeuvre) external payable {
        Enchere storage enchere = encheres[idOeuvre];
        require(block.timestamp < enchere.dateFin, "Enchere terminee");
        require(msg.value > enchere.montantMax, "Enchere insuffisante");

        // Rembourser l'ancien meilleur enchérisseur
        if (enchere.plusEncherisseur != address(0)) {
            payable(enchere.plusEncherisseur).transfer(enchere.montantMax);
        }

        enchere.montantMax = msg.value;
        enchere.plusEncherisseur = msg.sender;
        emit NouvelleOffre(idOeuvre, msg.sender, msg.value);
    }

    function cloturerEnchere(uint idOeuvre) external {
        Enchere storage enchere = encheres[idOeuvre];
        Oeuvre storage oeuvre = oeuvres[idOeuvre];

        require(block.timestamp >= enchere.dateFin, "Enchere en cours");
        require(!enchere.cloturee, "Deja cloturee");

        enchere.cloturee = true;

        if (enchere.montantMax >= enchere.prixReserve && enchere.plusEncherisseur != address(0)) {
            // Calcul et transferts
            uint frais = (enchere.montantMax * fraisPlateformePourcent) / 100;
            uint redevance = (enchere.montantMax * oeuvre.redevancePourcent) / 100;
            uint auVendeur = enchere.montantMax - frais - redevance;

            payable(oeuvre.proprietaire).transfer(auVendeur);
            payable(oeuvre.createur).transfer(redevance);
            payable(proprietairePlateforme).transfer(frais);

            // Propriété transférée
            oeuvre.proprietaire = enchere.plusEncherisseur;
            oeuvre.estEnEnchere = false;
            historiquesProprietaires[idOeuvre].push(enchere.plusEncherisseur);

            emit EnchereTerminee(idOeuvre, enchere.plusEncherisseur, enchere.montantMax);
        } else {
            // Pas de gagnant — rembourser le meilleur enchérisseur
            if (enchere.plusEncherisseur != address(0)) {
                payable(enchere.plusEncherisseur).transfer(enchere.montantMax);
            }
            oeuvre.estEnEnchere = false;
        }
    }

    // ==============================================
    // TRANSFERT DE PROPRIÉTÉ
    // ==============================================

    function transfererOeuvre(uint idOeuvre, address nouveauProprietaire) external {
        Oeuvre storage oeuvre = oeuvres[idOeuvre];
        oeuvre.proprietaire = nouveauProprietaire;
        oeuvre.estEnVente = false;
        historiquesProprietaires[idOeuvre].push(nouveauProprietaire);
    }

    // ==============================================
    // GESTION ADMINISTRATEUR
    // ==============================================

    function modifierFrais(uint nouveauFraisPourcent) external {
        fraisPlateformePourcent = nouveauFraisPourcent;
    }

    function modifierProprietaire(address nouveauProprietaire) external {
        proprietairePlateforme = nouveauProprietaire;
    }

    function retirerFondsPlateforme() external {
        payable(msg.sender).transfer(address(this).balance);
    }

    receive() external payable {}
}
