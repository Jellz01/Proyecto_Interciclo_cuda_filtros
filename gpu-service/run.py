"""Ejecución local para desarrollo (PyCharm / VS Code): python run.py

En producción/Docker se usa gunicorn con gunicorn.conf.py.
"""
import os

from app.api import create_app

if __name__ == "__main__":
    app = create_app()
    # threaded=True: varias conexiones HTTP a la vez; la GPU sigue con un solo worker.
    app.run(host=os.getenv("HOST", "0.0.0.0"), port=int(os.getenv("PORT", "5001")),
            threaded=True, debug=False, use_reloader=False)
