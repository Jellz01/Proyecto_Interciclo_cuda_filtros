-- Ejecutar en Supabase SQL Editor tras la prueba y descargar como CSV
-- (results/gpu_metrics_export.csv). Correlaciona cada procesamiento de k6 por request_id.
select r.id as request_id, p.username, r.filter_code, r.status::text as status, r.error_code,
       r.width, r.height,
       extract(epoch from (r.started_at - coalesce(r.queued_at, r.created_at)))*1000 as queue_wait_ms,
       r.gpu_service_ms, r.total_ms,
       m.block_x, m.block_y, m.block_z, m.grid_x, m.grid_y, m.grid_z, m.threads_total,
       m.kernel_launches, m.gpu_time, m.gpu_time_unit, m.gpu_name, m.service_task_id,
       r.created_at, r.started_at, r.finished_at
from processing_requests r
join profiles p on p.id = r.user_id
left join gpu_metrics m on m.request_id = r.id
where p.username like 'loadtest%'
  and r.created_at > now() - interval '6 hours'
order by r.created_at;
