# Contributing to Husika TTS

Husika TTS is developed by Speedykom for the ICPAC early-warning platform.
We welcome bug reports, documentation fixes, language expertise, evaluations
and code contributions through this repository.

## Start with an issue

For a bug, describe the language, expected and actual behaviour, software
versions and steps to reproduce it. Use a short, non-sensitive example.
For a new language, model or substantial change, discuss the proposal in an
issue before implementation. Native-speaker feedback is especially welcome;
please distinguish listening observations from measured evaluation results.

## Submit a change

1. Fork the repository and create a focused branch.
2. Keep the change small and explain the problem and resulting behaviour.
3. Run the relevant checks described in the README. Include the commands and
   results, and explain checks that require unavailable private resources.
4. Open a pull request against `main`. Link the issue, describe validation and
   identify any changes to dependencies, data, model provenance or licences.

Maintainers review technical quality, reproducibility, licence compatibility,
privacy and fit with the project. Acceptance and release timing remain with
the maintainers. A pull request does not need to include a new model or dataset.

## Notebooks and evaluation

Use configuration or environment variables for paths and credentials; never
embed tokens, keys or passwords. Submit notebooks with execution counts and
outputs cleared. Include dependency versions, the source revision, base-model
ID, dataset version, split rules and random seed where applicable. Explain
required companion files and cloud compute costs before a runnable step.
Do not silently publish artifacts or change repository visibility from a
notebook. Keep training, inference, evaluation and publication separate.

Use measured results and document limitations. Low error rates on an ASR
proxy do not replace listening checks by speakers of the target language.
Do not upload voice recordings, speaker mappings or transcripts unless the
project has documented permission for that specific distribution and use.

## Rights and licence scope

Original code and documentation in this repository are provided under
Apache-2.0 unless a file states otherwise. By intentionally submitting a
contribution for inclusion, you offer it under the applicable project licence
and confirm you have authority to do so. You retain copyright in your work;
contributing does not transfer copyright to Speedykom or any project partner.
Identify third-party material, its source, copyright notices and licence.

Model weights, training recordings, datasets and third-party components have
their own terms. In particular, MMS-derived weights identified as CC BY-NC 4.0
are not relicensed by the Apache-2.0 software licence. Include the exact
upstream model and dataset identifiers and permission evidence for proposed
artifacts. A public download alone is not evidence of permission to relicense.
Maintainers may decline material whose rights or speaker permissions are unclear.

Preserve applicable copyright, licence and NOTICE attributions when sharing
the work. Apache-2.0 permits forks and derivatives; upstream contributions are
encouraged, not required as an additional licence condition. The licence does
not grant trademark rights or imply endorsement by Speedykom, ICPAC, IGAD, GIZ,
the European Union, BMZ or other partners. Please distinguish an independent
derivative from the official project when presenting it.

## Working together

Be constructive, respect language communities and keep personal information
out of public issues. Discuss the work and evidence rather than the person.
For a private matter, contact Speedykom through https://speedykom.de.

See [LICENSE](LICENSE), [NOTICE](NOTICE) and [LICENSING.md](LICENSING.md).
