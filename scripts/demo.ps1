# Comprueba el despliegue GitOps y guarda la salida de cada paso en evidencias/.
# Uso (desde la raíz del repo):
#   powershell -ExecutionPolicy Bypass -File scripts\demo.ps1 -Paso estado|gitops|hpa|selfheal|final
param([string]$Paso = 'estado')
$ErrorActionPreference = 'Continue'
[Console]::OutputEncoding = [Text.Encoding]::UTF8
$ev = Join-Path (Split-Path $PSScriptRoot -Parent) 'evidencias'
New-Item -ItemType Directory -Force $ev | Out-Null

function Save-Step([string]$file, [string]$title, [scriptblock]$cmds) {
    $out = New-Object System.Collections.Generic.List[string]
    $out.Add("### $title")
    foreach ($c in ($cmds.ToString().Trim() -split "`n")) {
        $c = $c.Trim(); if (-not $c) { continue }
        $out.Add("PS> $c")
        $res = Invoke-Expression $c 2>&1 | Out-String -Width 200
        $out.Add($res.TrimEnd()); $out.Add('')
    }
    $text = $out -join "`n"
    Set-Content -Path (Join-Path $ev $file) -Value $text -Encoding utf8
    Write-Host $text
}

# Muestra HPA, réplicas y CPU cada 15 s, con la hora.
# Termina antes si se llega al número de réplicas indicado en -Hasta.
function Watch-Hpa([int]$veces, [int]$Hasta = 0) {
    '{0,-10}{1,-16}{2,-12}{3}' -f 'HORA', 'CPU/OBJETIVO', 'DESEADAS', 'LISTAS'
    for ($i = 0; $i -lt $veces; $i++) {
        $h = kubectl -n gitops-demo get hpa webapp -o json | ConvertFrom-Json
        $d = kubectl -n gitops-demo get deploy webapp -o json | ConvertFrom-Json
        $cpu = $h.status.currentMetrics[0].resource.current.averageUtilization
        '{0,-10}{1,-16}{2,-12}{3}' -f (Get-Date -Format 'HH:mm:ss'), "$cpu% / 50%", $h.status.desiredReplicas, $d.status.readyReplicas
        if ($Hasta -and $h.status.desiredReplicas -eq $Hasta -and $d.status.readyReplicas -eq $Hasta) { break }
        Start-Sleep 15
    }
}

# Espera a que Argo CD aplique el último commit, sin refresco manual.
function Watch-Sync {
    $head = git rev-parse HEAD
    '{0,-10}{1,-10}{2,-11}{3,-13}{4}' -f 'HORA', 'REVISION', 'SYNC', 'SALUD', 'MENSAJE DE LA APP'
    for ($i = 0; $i -lt 40; $i++) {
        $a = kubectl -n argocd get application webapp -o json | ConvertFrom-Json
        $m = (curl.exe -s http://localhost:30080/ | ConvertFrom-Json).message
        '{0,-10}{1,-10}{2,-11}{3,-13}{4}' -f (Get-Date -Format 'HH:mm:ss'), $a.status.sync.revision.Substring(0, 7), $a.status.sync.status, $a.status.health.status, $m
        if ($a.status.sync.revision -eq $head -and $a.status.health.status -eq 'Healthy' -and $m -match 'version 2') { break }
        Start-Sleep 15
    }
}

if ($Paso -eq 'estado') {
Save-Step '01-cluster.txt' 'Clúster, Metrics Server y Argo CD' {
kubectl get nodes
kubectl -n kube-system get deployment metrics-server
kubectl top nodes
kubectl -n argocd get pods
}
Save-Step '02-application.txt' 'Aplicación de Argo CD con sincronización automática' {
kubectl -n argocd get application webapp
kubectl -n argocd get application webapp -o jsonpath='{.spec.source}'
kubectl -n argocd get application webapp -o jsonpath='{.spec.syncPolicy}'
kubectl -n argocd get application webapp -o 'custom-columns=REVISION:.status.sync.revision,OPERACION:.status.operationState.phase,AUTOMATICA:.status.operationState.operation.initiatedBy.automated'
}
Save-Step '03-deployment.txt' 'Deployment: 2 réplicas, labels, selector y recursos' {
kubectl -n gitops-demo get deployment,replicaset,pods --show-labels
kubectl -n gitops-demo describe deployment webapp
}
Save-Step '04-service.txt' 'Service NodePort y acceso a la aplicación' {
kubectl -n gitops-demo get service webapp -o wide
kubectl -n gitops-demo get endpointslices -l kubernetes.io/service-name=webapp
curl.exe -s -w '\nHTTP %{http_code}\n' http://localhost:30080/
}
Save-Step '05-hpa.txt' 'HPA en reposo' {
kubectl -n gitops-demo get hpa webapp
kubectl -n gitops-demo top pods
kubectl -n gitops-demo describe hpa webapp
}
}

if ($Paso -eq 'gitops') {
Save-Step '06-gitops.txt' 'GitOps: un commit en Git se despliega solo' {
git show --stat --format='%h %s' HEAD
git diff HEAD~1 HEAD -- k8s/deployment.yml
git push origin main
Watch-Sync
kubectl -n gitops-demo get replicaset,pods
}
}

if ($Paso -eq 'hpa') {
Save-Step '07-hpa-subida.txt' 'HPA: aumento de réplicas con carga' {
kubectl -n gitops-demo apply -f scripts/carga.yml
Watch-Hpa 10
kubectl -n gitops-demo get hpa webapp
kubectl -n gitops-demo get pods -l app=webapp -o wide
kubectl -n gitops-demo top pods
kubectl -n argocd get application webapp
}
Save-Step '08-hpa-bajada.txt' 'HPA: disminución de réplicas sin carga' {
kubectl -n gitops-demo delete -f scripts/carga.yml
Watch-Hpa 30 -Hasta 2
kubectl -n gitops-demo get hpa webapp
kubectl -n gitops-demo get pods -l app=webapp
kubectl -n gitops-demo get events --field-selector involvedObject.kind=HorizontalPodAutoscaler,reason=SuccessfulRescale --sort-by=.lastTimestamp
}
}

if ($Paso -eq 'selfheal') {
Save-Step '09-selfheal.txt' 'Self-heal: Argo CD revierte un cambio hecho a mano' {
kubectl -n gitops-demo patch service webapp --type merge -p '{\"spec\":{\"type\":\"ClusterIP\"}}'
kubectl -n gitops-demo get service webapp
Start-Sleep 20
kubectl -n gitops-demo get service webapp
kubectl -n argocd get application webapp
}
}

if ($Paso -eq 'final') {
Save-Step '10-estado-final.txt' 'Estado final' {
kubectl -n argocd get application webapp
kubectl -n gitops-demo get all
kubectl -n argocd get application webapp -o jsonpath='{range .status.history[*]}{.id}{\"  \"}{.revision}{\"  \"}{.deployedAt}{\"\n\"}{end}'
}
}
