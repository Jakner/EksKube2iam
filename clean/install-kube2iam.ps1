# ==========================================================
# kube2iam Install Script - PowerShell Compatible (Final)
# ==========================================================

Write-Host "`n==============================================="
Write-Host " Instalação automática do kube2iam (PowerShell)"
Write-Host "==============================================="

# ------------ CONFIG ----------------
$AWS_REGION = "us-east-2"
$QUEUE_NAME = "cloudtrail-s3-events"
$SERVICE_ACCOUNT = "vector-sa"
$NAMESPACE = "default"

# ------------ AWS ACCOUNT ------------
$ACCOUNT_ID = (aws sts get-caller-identity --query "Account" --output text)
Write-Host "Conta AWS detectada: $ACCOUNT_ID"

$QUEUE_ARN = "arn:aws:sqs:${AWS_REGION}:${ACCOUNT_ID}:${QUEUE_NAME}"
Write-Host "Queue ARN: $QUEUE_ARN`n"

# ------------ Kubernetes Check --------
kubectl get nodes

# ------------ Get Node Role ------------
$INSTANCE_PROFILE_ARN = (aws ec2 describe-instances `
    --query "Reservations[0].Instances[0].IamInstanceProfile.Arn" `
    --output text)

$INSTANCE_PROFILE_NAME = $INSTANCE_PROFILE_ARN.Split("/")[-1]

$NODE_ROLE = (aws iam get-instance-profile `
    --instance-profile-name $INSTANCE_PROFILE_NAME `
    --query "InstanceProfile.Roles[0].RoleName" `
    --output text)

Write-Host "`nNode Role detectada: $NODE_ROLE`n"

# ------------ Create kube2iam Role ------------
$APP_ROLE_NAME = "VectorSQSRole"

$TRUST_DOC = @'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": { "AWS": "arn:aws:iam::ACCOUNT_ID:role/NODE_ROLE" },
      "Action": "sts:AssumeRole"
    }
  ]
}
'@

$TRUST_DOC = $TRUST_DOC.Replace("ACCOUNT_ID", $ACCOUNT_ID)
$TRUST_DOC = $TRUST_DOC.Replace("NODE_ROLE", $NODE_ROLE)

$TRUST_DOC | Out-File -Encoding ascii "trust.json"

aws iam create-role `
  --role-name $APP_ROLE_NAME `
  --assume-role-policy-document file://trust.json `
  2>$null

aws iam update-assume-role-policy `
  --role-name $APP_ROLE_NAME `
  --policy-document file://trust.json

# ------------ Attach SQS Policy ------------
$POLICY_DOC = @'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "sqs:ReceiveMessage",
        "sqs:DeleteMessage",
        "sqs:GetQueueAttributes"
      ],
      "Resource": "QUEUE_ARN"
    }
  ]
}
'@

$POLICY_DOC = $POLICY_DOC.Replace("QUEUE_ARN", $QUEUE_ARN)
$POLICY_DOC | Out-File -Encoding ascii "policy.json"

aws iam put-role-policy `
  --role-name $APP_ROLE_NAME `
  --policy-name VectorSQSPolicy `
  --policy-document file://policy.json

# ------------ Install kube2iam ------------
if (-not (Get-Command helm -ErrorAction SilentlyContinue)) {
    Write-Host "Helm não encontrado! Instale com:"
    Write-Host "   choco install kubernetes-helm"
    exit
}

helm repo add kube2iam https://jtblin.github.io/kube2iam/ | Out-Null
helm repo update | Out-Null

helm upgrade --install kube2iam kube2iam/kube2iam `
  --namespace kube-system `
  --set host.interface="eni+"

# ------------ Create ServiceAccount ------------
kubectl create sa $SERVICE_ACCOUNT -n $NAMESPACE 2>$null

kubectl annotate sa $SERVICE_ACCOUNT `
  -n $NAMESPACE `
  iam.amazonaws.com/role="$APP_ROLE_NAME" `
  --overwrite

# ------------ POD TEST YAML WITH SAFE HERE-STRING ------------
$POD_TEST = @'
apiVersion: v1
kind: Pod
metadata:
  name: vector-test
  namespace: __NAMESPACE__
  annotations:
    iam.amazonaws.com/role: "__APP_ROLE__"
spec:
  containers:
  - name: aws-cli
    image: amazon/aws-cli
    command: ["sh", "-c", "aws sts get-caller-identity"]
'@

$POD_TEST = $POD_TEST.Replace("__NAMESPACE__", $NAMESPACE)
$POD_TEST = $POD_TEST.Replace("__APP_ROLE__", $APP_ROLE_NAME)

$POD_TEST | Out-File -Encoding ascii "pod-test.yaml"

kubectl apply -f pod-test.yaml

Write-Host "`nAgora rode:"
Write-Host "kubectl logs vector-test -n $NAMESPACE"
Write-Host "`n============================================="
Write-Host " kube2iam instalado e configurado! "
Write-Host "============================================="
