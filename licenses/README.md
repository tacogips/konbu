# Third-Party Data and Model Licences

The compiled dictionary (`konbu.dict`) incorporates data derived from Google Mozc
(revision `83e3c2bc7dd937cdfaeefc12dffce68a1e4a58bb`), whose open-source dictionary
data combines:

- [MOZC.txt](MOZC.txt): Google Mozc (BSD-3-Clause)
- [IPADIC.txt](IPADIC.txt): IPAdic / NAIST licence
- [ICOT.txt](ICOT.txt): ICOT Free Software conditions
- [OKINAWA.txt](OKINAWA.txt): Okinawa dictionary (Public Domain)

Downloadable language models are fetched directly by the user from Hugging Face
and are never bundled inside `Konbu.app`. Their licences, attributions, base-model
provenance, and local quantization/conversion notices are documented in:

- [MODELS.md](MODELS.md): Model attributions, pinned revisions, base models, and local conversion notes (`genmai-90M`, `genmai-310M`)
- [CC-BY-SA-4.0.txt](CC-BY-SA-4.0.txt): Creative Commons Attribution-ShareAlike 4.0 International Public License

The UI layer builds against the pinned first-party `tacogips/gekko` submodule
(`vendor/gekko`, revision `754654df834670c1a6872eaa759d8ca21675c700`).

These notices are bundled in `Konbu.app/Contents/Resources/licenses/`.
