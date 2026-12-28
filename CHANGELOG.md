# Changelog

## [1.5.0](https://github.com/domestik-io/domestik-ci/compare/v1.4.0...v1.5.0) (2026-12-28)


### Features

* build a component from a subfolder ([#36](https://github.com/domestik-io/domestik-ci/issues/36)) ([52a216b](https://github.com/domestik-io/domestik-ci/commit/52a216bda56f829e99ff7360c93d97bbc27aad5a))

## [1.4.0](https://github.com/domestik-io/domestik-ci/compare/v1.3.1...v1.4.0) (2026-12-27)


### Features

* deploy and promote read the folder of a component ([#34](https://github.com/domestik-io/domestik-ci/issues/34)) ([a60ad5e](https://github.com/domestik-io/domestik-ci/commit/a60ad5eae4663edfc19ace406abaa59fbc7cbb5e))

## [1.3.1](https://github.com/domestik-io/domestik-ci/compare/v1.3.0...v1.3.1) (2026-12-26)


### Bug Fixes

* update the open release PR through the REST API (DOM-103) ([#32](https://github.com/domestik-io/domestik-ci/issues/32)) ([53b32dd](https://github.com/domestik-io/domestik-ci/commit/53b32dd6d439b2183ca26479e468d32b288724e0))

## [1.3.0](https://github.com/domestik-io/domestik-ci/compare/v1.2.0...v1.3.0) (2026-12-24)


### Features

* declare the environment of every job that reads a secret (DOM-73) ([#30](https://github.com/domestik-io/domestik-ci/issues/30)) ([8228a81](https://github.com/domestik-io/domestik-ci/commit/8228a811381f2d705e0fcc3cf1724784ff530be4))

## [1.2.0](https://github.com/domestik-io/domestik-ci/compare/v1.1.4...v1.2.0) (2026-12-17)


### Bug Fixes

* final review of sub-project 02 (DOM-51) ([#27](https://github.com/domestik-io/domestik-ci/issues/27)) ([d2d3b97](https://github.com/domestik-io/domestik-ci/commit/d2d3b9703836b09e63b2c1cc74a830fa4600faa6))


### Miscellaneous Chores

* release 1.2.0 ([#29](https://github.com/domestik-io/domestik-ci/issues/29)) ([f9a3b51](https://github.com/domestik-io/domestik-ci/commit/f9a3b5195269c3b73f3140b81d813350b037b700))

## [1.1.4](https://github.com/domestik-io/domestik-ci/compare/v1.1.3...v1.1.4) (2026-12-16)


### Bug Fixes

* **build:** build the buildpack layers in /layers, not under /tmp (DOM-71) ([#25](https://github.com/domestik-io/domestik-ci/issues/25)) ([552e335](https://github.com/domestik-io/domestik-ci/commit/552e335c133173bff239748ec956d207419aa2b1))

## [1.1.3](https://github.com/domestik-io/domestik-ci/compare/v1.1.2...v1.1.3) (2026-12-16)


### Bug Fixes

* **build:** serve public/ for PHP buildpacks, pass the BP_ variables of the job (DOM-69) ([#23](https://github.com/domestik-io/domestik-ci/issues/23)) ([f6c424b](https://github.com/domestik-io/domestik-ci/commit/f6c424bb47d3fe56d052b49749c19c948c483aaa))

## [1.1.2](https://github.com/domestik-io/domestik-ci/compare/v1.1.1...v1.1.2) (2026-12-11)


### Bug Fixes

* **changelog:** check mode no longer requires the branch (DOM-56) ([#21](https://github.com/domestik-io/domestik-ci/issues/21)) ([04255a5](https://github.com/domestik-io/domestik-ci/commit/04255a55a671dc8cef5549d229ddff095684aa4c))

## [1.1.1](https://github.com/domestik-io/domestik-ci/compare/v1.1.0...v1.1.1) (2026-12-10)


### Bug Fixes

* catalogue 1.1.1 — MR branch name, changelog push, skipped GitHub jobs (DOM-53) ([#19](https://github.com/domestik-io/domestik-ci/issues/19)) ([8692105](https://github.com/domestik-io/domestik-ci/commit/8692105d33f39c721d3f4a45c76c9ff9b883a1bf))

## [1.1.0](https://github.com/domestik-io/domestik-ci/compare/v1.0.0...v1.1.0) (2026-12-07)


### Features

* **ci:** declare GitLab environments on deploy jobs (DOM-49) ([1703de9](https://github.com/domestik-io/domestik-ci/commit/1703de9935c2c5adaa82f70b4c730023472356ac))
* **ci:** declare GitLab environments on deploy jobs (DOM-49) ([17e51a0](https://github.com/domestik-io/domestik-ci/commit/17e51a073b4384fd4b82c0b38bee3adab1a7266c))

## [1.0.0](https://github.com/domestik-io/domestik-ci/compare/v0.3.0...v1.0.0) (2026-12-07)


### Features

* **ci:** changelog, release-tag, branch rules and flow components ([1ad6b1b](https://github.com/domestik-io/domestik-ci/commit/1ad6b1b306eec3e7427fee4d7eb7c7c4614b48a5))
* **ci:** changelog, release-tag, branch rules and flow components (DOM-30) ([233b455](https://github.com/domestik-io/domestik-ci/commit/233b45511e2e0d2bbe7c64cf39311c7e8f6a92da))


### Bug Fixes

* **ci:** harden the release flows (review round 1) ([ac7f735](https://github.com/domestik-io/domestik-ci/commit/ac7f7352d035fbbde7aaa641735dbf97ccdca09a))
* **ci:** promote fetches rc revisions missing from the clone (DOM-30) ([7b1ade8](https://github.com/domestik-io/domestik-ci/commit/7b1ade830899f9433c6a3637acac8c413a20e462))
* **ci:** release flows wait for full validation, rc candidate after squash (DOM-30) ([361ac6e](https://github.com/domestik-io/domestik-ci/commit/361ac6ef6e11e2c74b3312b0cb7814a4ab1a8e4a))

## [0.3.0](https://github.com/domestik-io/domestik-ci/compare/v0.2.1...v0.3.0) (2026-12-06)


### Features

* **ci:** deploy skips revisions older than the deployed one (DOM-29) ([6fe7f85](https://github.com/domestik-io/domestik-ci/commit/6fe7f85031f9b1acfcf7807031de08c6244e2afa))
* **ci:** promote and deploy components (DOM-29) ([e6c8df0](https://github.com/domestik-io/domestik-ci/commit/e6c8df09985ef0bdc3403822e7efbfb32095417e))
* **ci:** promote and deploy components (DOM-29) ([3f61946](https://github.com/domestik-io/domestik-ci/commit/3f6194627fd3119d5bbb78cc283ca27f6aaeaa39))


### Bug Fixes

* **ci:** deploy guard works on GitHub, validates deployed image, reports git errors (DOM-29) ([3aa0caf](https://github.com/domestik-io/domestik-ci/commit/3aa0caf83f3a156b6e7b7d292930c301ef378bab))
* **ci:** deploy waits for promote, label wins in promote, no retry on remote rejection (DOM-29) ([601efd1](https://github.com/domestik-io/domestik-ci/commit/601efd1efb9e2247a0da9fe1781736b0a3247b15))
* **ci:** explicit if for shellcheck 0.9 (DOM-29) ([e7edd9a](https://github.com/domestik-io/domestik-ci/commit/e7edd9a6ed6a6f3858ac374c66933299026e39b4))

## [0.2.1](https://github.com/domestik-io/domestik-ci/compare/v0.2.0...v0.2.1) (2026-12-06)


### Bug Fixes

* **ci:** absolute dockerfile path, python lint without dependency file (DOM-28) ([751a71f](https://github.com/domestik-io/domestik-ci/commit/751a71fa723bb1aafada8e02d7fdc7b914faf968))
* **ci:** absolute dockerfile path, python lint without dependency file (DOM-28) ([e3cf655](https://github.com/domestik-io/domestik-ci/commit/e3cf655e2a83da6224c2c770869f9123294a22e5))
* **ci:** doccheck finds every wrapper form and rejects empty sections (DOM-28) ([86af4cf](https://github.com/domestik-io/domestik-ci/commit/86af4cf3ab9b77ed6edde97d2049daa5b207ec18))
* **ci:** doccheck finds every wrapper form and rejects empty sections (DOM-28) ([3ed2a77](https://github.com/domestik-io/domestik-ci/commit/3ed2a777068c3c1ed1e7650ff8779c80107f71fe))
* **ci:** gh-run workspace permissions and per-component variables (DOM-28) ([bb30e99](https://github.com/domestik-io/domestik-ci/commit/bb30e99bbc631fc319ddb30d807909efdfe21f6c))
* **ci:** gh-run workspace permissions and per-component variables (DOM-28) ([21a33db](https://github.com/domestik-io/domestik-ci/commit/21a33db3110239b489a607abd6ad1d3a35785282))

## [0.2.0](https://github.com/domestik-io/domestik-ci/compare/v0.1.0...v0.2.0) (2026-12-05)


### Features

* **ci:** lint, test, build, push and scan components ([a60b338](https://github.com/domestik-io/domestik-ci/commit/a60b338bb33b8a71652848754e25f82c3689423c))
* **ci:** lint, test, build, push and scan components (DOM-28) ([0c9ff45](https://github.com/domestik-io/domestik-ci/commit/0c9ff45eb4ed0a3a35c7f0bfb5da7fc3ba6f09ff))


### Bug Fixes

* **ci:** shellcheck 0.9 findings, pipefail guard and scan image check (DOM-28) ([a1ca347](https://github.com/domestik-io/domestik-ci/commit/a1ca347256613f40a25101531a47cdc10fd6ac35))
* **ci:** shellcheck directive shell=sh, readable by shellcheck 0.9 (DOM-28) ([56ef4d0](https://github.com/domestik-io/domestik-ci/commit/56ef4d0bff75eef848f3c5b3545da2db1b774507))

## 0.1.0 (2026-12-05)


### Features

* **ci:** catalog skeleton with doc check ([3953053](https://github.com/domestik-io/domestik-ci/commit/3953053b8709366f8ed3d08bff6a72b201a965d1))
* **ci:** catalog skeleton with doc check (DOM-27) ([75f810b](https://github.com/domestik-io/domestik-ci/commit/75f810ba38d1119c5f8f014704131441b976815f))

## Changelog

Tenu par release-please à partir des Conventional Commits.
