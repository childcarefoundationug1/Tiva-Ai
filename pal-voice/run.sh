#!/bin/sh
# Dev run. Set your own provider values; keys stay in the environment on the server only.
export PAL_DEV_OPEN=1                       # remove in any non-local setup; then set PAL_API_TOKEN
# export PAL_LLM_BASE_URL=https://.../v1  PAL_LLM_API_KEY=...  PAL_LLM_MODEL=...
# export PAL_STT_BASE_URL=https://.../v1  PAL_STT_API_KEY=...  PAL_STT_MODEL=...
# export PAL_DEV_STUB=1                     # offline echo LLM, UI testing only
python -m gateway.server
