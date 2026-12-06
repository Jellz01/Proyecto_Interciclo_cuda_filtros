# Un solo proceso (el registro de tareas y el contexto CUDA viven en memoria de
# ese proceso) con varios hilos HTTP. NO usar preload_app: el contexto CUDA no
# sobrevive a fork().
import os

bind = f"0.0.0.0:{os.getenv('PORT', '5001')}"
workers = 1
worker_class = "gthread"
threads = int(os.getenv("HTTP_THREADS", "32"))
timeout = 120
graceful_timeout = 30
accesslog = "-"
access_log_format = '%(h)s "%(r)s" %(s)s %(b)s %(M)sms task=%({x-task-id}o)s'
