#!/bin/bash
set -e

#########################################
# CONFIGURAÇÕES
#########################################

AWS_REGION="us-east-2"
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
CLUSTER_NAME="meu-cluster"
NODE_IAM_ROLE="EC2NodeRole"     # ALTERAR: nome da Role da sua EC2 Instance Profile
KUBE2IAM_NAMESPACE="kube-system"

echo "==========================================="
echo "Instalação Automática do kube2iam"
echo "Conta: $ACCOUNT_ID | Região: $AWS_REGION"
echo "==========================================="

#########################################
# 1. Verificar kubectl e cluster
#########################################

echo "🔍 Verificando acesso ao cluster..."
kubectl get nodes

#########################################
# 2. Permitir que a IAM Role da EC2 assuma outras roles
#########################################

echo "🔧 Atualizando IAM Role da EC2 para permitir AssumeRole..."

cat > ec2-trust-update.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": "sts:AssumeRole",
      "Resource": "*"
    }
  ]
}
EOF

aws iam put-role-policy \
  --role-name "$NODE_IAM_ROLE" \
  --policy-name AllowAssumeRole \
  --policy-document file://ec2-trust-update.json

echo "✔ EC2 Instance Role atualizada."

#########################################
# 3. Criar IAM Role para aplicações via kube2iam
#########################################

ROLE_NAME="VectorSQSRole"
echo "🔧 Criando IAM Role para aplicações: $ROLE_NAME"

cat > app-trust-policy.json <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "AWS": "arn:aws:iam::$ACCOUNT_ID:role/$NODE_IAM_ROLE"
      },
      "Action": "sts:AssumeRole"
    }
  ]
}
EOF

aws iam create-role \
  --role-name "$ROLE_NAME" \
  --assume-role-policy-document file://app-trust-policy.json

echo "✔ IAM Role criada: $ROLE_NAME"

#########################################
# 4. Adicionar permissões (exemplo: SQS)
#########################################

echo "🔧 Criando policy para acesso ao SQS"

cat > sqs-policy.json <<EOF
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
      "Resource": "arn:aws:sqs:$AWS_REGION:$ACCOUNT_ID:cloudtrail-s3-events"
    }
  ]
}
EOF

aws iam put-role-policy \
  --role-name "$ROLE_NAME" \
  --policy-name SQSPermissions \
  --policy-document file://sqs-policy.json

echo "✔ Policy anexada."

#########################################
# 5. Instalar kube2iam via Helm
#########################################

echo "📦 Instalando kube2iam via Helm…"

helm repo add kube2iam https://jtblin.github.io/kube2iam/
helm repo update

helm upgrade --install kube2iam kube2iam/kube2iam \
  --namespace "$KUBE2IAM_NAMESPACE" \
  --set host.iptables=true \
  --set host.interface=eth0 \
  --set aws.region="$AWS_REGION" \
  --set baseRoleARN="arn:aws:iam::$ACCOUNT_ID:role/" \
  --set verbose=true

echo "✔ kube2iam instalado."

#########################################
# 6. Testar kube2iam
#########################################

echo "🧪 Criando Pod de teste…"

cat <<EOF | kubectl apply -f -
apiVersion: v1
kind: Pod
metadata:
  name: kube2iam-test
  annotations:
    iam.amazonaws.com/role: "arn:aws:iam::$ACCOUNT_ID:role/$ROLE_NAME"
spec:
  containers:
    - name: test
      image: amazonlinux
      command: ["sleep", "3600"]
EOF

echo "Aguardando Pod iniciar..."
sleep 10

echo "🔍 Testando credenciais STS via kube2iam:"
kubectl exec kube2iam-test -- curl -s http://169.254.169.254/latest/meta-data/iam/security-credentials/

echo ""
echo "👉 Se o nome da Role aparecer acima, kube2iam está funcionando."

#########################################

echo "==========================================="
echo "✔ kube2iam instalado e funcional!"
echo "==========================================="
