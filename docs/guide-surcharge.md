# Surcharger ou remplacer un composant

Le fichier CI de votre dépôt (`.gitlab-ci.yml` ou `.github/workflows/domestik.yml`) vous appartient. Domestik l'écrit une seule fois, à la création du projet, et ne le réécrit jamais. Toute évolution proposée par Domestik (changement de flow, nouvelle version majeure du catalogue) arrive sous forme de merge request, que vous acceptez ou non.

Ce fichier inclut des composants de ce catalogue. Vous pouvez à tout moment :

- **changer une entrée** d'un composant (commande de test, Dockerfile, blocage du scan…) ;
- **surcharger un job** : sur GitLab, les jobs du catalogue portent des noms stables (`domestik:test`, `domestik:build`…). Redéfinir un job du même nom dans votre fichier remplace les clés que vous indiquez ;
- **ajouter vos propres jobs** à côté de ceux du catalogue ;
- **retirer un composant**, ou retirer tous les includes et écrire votre CI vous-même.

Seule contrainte pour garder le déploiement automatique : produire une image dans Harbor, puis mettre à jour `envs/<env>/image.yaml` dans le dépôt de configuration (c'est ce que font les composants `push` et `deploy`). Le check `domestik / status` reste le seul check requis pour merger.

Chaque page de [composant](components/) a une section « Surcharger » avec un exemple. Les exemples complets (surcharger `domestik:test`, ajouter un job, remplacer le composant de flow par les composants unitaires) arrivent avec les composants de flow.
