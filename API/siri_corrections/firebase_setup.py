"""Firebase initialisation shared by review.py and apply.py.

Both run outside Cloud Functions: in GitHub Actions with the deploy service
account, or on a laptop with `gcloud auth application-default login`. The
project id comes from `API/.firebaserc` because laptop credentials don't
carry one.
"""
from __future__ import annotations

import json
import os
from pathlib import Path
from typing import Any

FIREBASERC = Path(__file__).resolve().parent.parent / ".firebaserc"


def project_id(firebaserc: Path = FIREBASERC) -> str:
    """`GOOGLE_CLOUD_PROJECT` when set, else the `.firebaserc` default project."""
    return os.environ.get("GOOGLE_CLOUD_PROJECT") or json.loads(firebaserc.read_text(encoding="utf-8"))["projects"]["default"]


def firestore_client() -> Any:
    import firebase_admin
    from firebase_admin import firestore

    if not firebase_admin._apps:
        firebase_admin.initialize_app(options={"projectId": project_id()})
    return firestore.client()
