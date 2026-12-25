# ArtToken : audit et sécurisation

Projet du module Sécurité Blockchain et Contrats Intelligents.

> `ArtToken_vulnerable.sol` contient des failles volontaires. Ne jamais le déployer sur un réseau public.

## Contenu

| Fichier | Rôle |
|---|---|
| `src/ArtToken_vulnerable.sol` | Contrat fourni, retranscrit depuis l'énoncé |
| `src/ArtToken_Attaquant.sol` | Étape 2, à ajouter par le groupe |
| `src/ArtToken_Securise.sol` | Étape 3, corrections repérées de [F1] à [F17] |
| `test/ArtToken_Securise.t.sol` | Spécifications, non-régression, fuzzing |
| `test/ArtToken_Invariants.t.sol` | Invariants sur des séquences aléatoires |

## Lancer les tests

Installer [Foundry](https://book.getfoundry.sh), puis :

```bash
forge build
forge test
forge coverage --ir-minimum
```

Les bibliothèques (`forge-std`, `ReentrancyGuard` d'OpenZeppelin 5.0.2) sont incluses dans `lib/`.

## Remix

Ouvrir les fichiers de `src/` dans Remix, compilateur 0.8.20. L'import OpenZeppelin est résolu automatiquement.
