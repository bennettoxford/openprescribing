-- creates a view for all VMPS and AMPs showing their formulation (e.g. "Oral tablet")

WITH vmps AS (
  SELECT
    'vmp' AS obj_type,
    1 AS order_key,
    id AS vpid,
    id AS snomed_id,
    bnf_code,
    nm AS name,
    vtm AS vtm,
    form.descr AS formulation
  FROM {project}.{dmd}.vmp
  INNER JOIN {project}.{dmd}.dform ON vmp.id = dform.vmp
  INNER JOIN {project}.{dmd}.form ON dform.form = form.cd

),

amps AS (
  -- Find all AMPs with BNF codes belonging to the VMPs
  SELECT
    'amp' AS obj_type,
    2 AS order_key,
    vmp AS vpid,
    id AS snomed_id,
    amp.bnf_code,
    amp.descr AS name,
    vmps.vtm AS vtm,
    formulation
  FROM {project}.{dmd}.amp
  INNER JOIN vmps ON amp.vmp = vmps.vpid
  WHERE vmp in (SELECT vpid FROM vmps) AND amp.bnf_code IS NOT NULL
),

all_objs AS (
  -- Bung them all together
  SELECT * FROM vmps
  UNION ALL
  SELECT * FROM amps
)

-- Sort them by BNF code, and then by VMP -> AMP
SELECT
  obj_type,
  vpid,
  snomed_id,
  all_objs.bnf_code,
  all_objs.name AS dmd_name,
  presentation.name AS bnf_name,
  all_objs.vtm AS vtm,
  formulation
FROM all_objs
INNER JOIN {project}.{hscic}.presentation
  ON all_objs.bnf_code = presentation.bnf_code
ORDER BY bnf_code, order_key
