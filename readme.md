# Vector + SQS + EKS (kube2iam IMDSv2) – Log Pipeline

Este repositório documenta a configuração de um pipeline de logs utilizando:

- **AWS CloudTrail → S3 → SQS → Vector → stdout/API**
- **EKS com kube2iam (IMDSv2)** para fornecer permissões AWS ao pod
- **Vector API habilitada** para monitoramento via `vector top`
- **Service LoadBalancer** para acesso externo ao painel de monitoramento

---

## 🚀 Arquitetura


O Vector consome eventos de S3 enviados ao SQS e realiza parsing/decodificação do CloudTrail.

---

## 📌 Pré-requisitos

- AWS CLI configurado  
- kubectl  
- eksctl  
- Conta AWS com permissões para IAM, EC2, EKS  
- Par de chaves SSH (`eks-key`) se quiser acessar os nodes  

---

📁 Criar namespace para o Vector

Antes de aplicar qualquer recurso do Vector:

kubectl create namespace vector

📁 Criar namespace para o Kube2Iam

Antes de aplicar qualquer recurso do Kube2Iam:

kubectl create namespace kube-system

📁 Criar namespace para o serviceAccountName

Antes de aplicar qualquer recurso do serviceAccountName:

kubectl create namespace kube2iam
kubectl apply -f vector-test.yaml


📦 Deploy do kube2iam (namespace kube-system)

O kube2iam sempre roda no namespace kube-system, porque atua como DaemonSet interceptando chamadas IMDS nos nós.

Aplicar:

kubectl apply -f kube2iam.yaml -n kube-system


Verificar:

kubectl get pods -n kube-system | grep kube2iam





## 🏗️ Criando o cluster EKS com kube2iam + IMDSv2

```yaml
apiVersion: eksctl.io/v1alpha5
kind: ClusterConfig

metadata:
  name: kube2iam-test
  region: us-east-2
  version: "1.30"

iam:
  withOIDC: false  # kube2iam usa IMDS

nodeGroups:
  - name: ng-kube2iam
    instanceType: t3.small
    desiredCapacity: 2
    amiFamily: AmazonLinux2
    disableIMDSv1: true        # IMDSv2 obrigatório
    disablePodIMDS: false
    ssh:
      allow: true
      publicKeyName: eks-key

Criar cluster:

eksctl create cluster -f cluster.yaml

🔐 Criando Role e Policy para o Vector (SQS)

{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "sqs:ReceiveMessage",
        "sqs:GetQueueAttributes",
        "sqs:GetQueueUrl",
        "sqs:DeleteMessage",
        "sqs:DeleteMessageBatch"
      ],
      "Resource": "arn:aws:sqs:us-east-2:<ACCOUNT_ID>:cloudtrail-s3-events"
    }
  ]
}

Criar policy e role:

aws iam create-policy --policy-name VectorSQSPolicy --policy-document file://policy.json
aws iam create-role --role-name VectorSQSRole \
  --assume-role-policy-document file://trust.json
aws iam attach-role-policy --role-name VectorSQSRole \
  --policy-arn arn:aws:iam::<ACCOUNT_ID>:policy/VectorSQSPolicy


📦 Deploy do kube2iam

kubectl apply -f https://raw.githubusercontent.com/jtblin/kube2iam/master/deployments/k8s/kube2iam.yaml


📁 ConfigMap do Vector (vector.yaml)

apiVersion: v1
kind: ConfigMap
metadata:
  name: vector-config
  namespace: vector
data:
  vector.yaml: |
    api:
      enabled: true
      address: 0.0.0.0:8686

    sources:
      sqs_source:
        type: aws_sqs
        queue_url: "https://sqs.us-east-2.amazonaws.com/<ACCOUNT_ID>/cloudtrail-s3-events"
        region: "us-east-2"

    transforms:
      decode_cloudtrail:
        type: remap
        inputs: [sqs_source]
        source: |
          . = parse_json!(.message)
          if exists(.Message) { .Message = parse_json!(.Message) }
          if exists(.Message.Records) {
            .records = .Message.Records
            if exists(.Message.Records[0].Sns.Message) {
              .cloudtrail_raw = parse_json!(.Message.Records[0].Sns.Message)
            }
          }
          if exists(.records[0].s3) { .cloudtrail_raw = .records[0] }
          del(.Message)
          del(.records)
          .cloudtrail = .cloudtrail_raw
          del(.cloudtrail_raw)

    sinks:
      stdout:
        type: console
        inputs: [decode_cloudtrail]
        encoding:
          codec: json
Aplicar:

kubectl apply -f vector-config.yaml


🚀 Deployment do Vector

apiVersion: apps/v1
kind: Deployment
metadata:
  name: vector
  namespace: vector
spec:
  replicas: 1
  selector:
    matchLabels:
      app: vector
  template:
    metadata:
      labels:
        app: vector
      annotations:
        iam.amazonaws.com/role: "arn:aws:iam::<ACCOUNT_ID>:role/VectorSQSRole"
    spec:
      containers:
        - name: vector
          image: timberio/vector:0.36.0-debian
          volumeMounts:
            - name: vector-config
              mountPath: /etc/vector/vector.yaml
              subPath: vector.yaml
      volumes:
        - name: vector-config
          configMap:
            name: vector-config
Deploy:

kubectl apply -f vector-deploy.yaml

📡 Habilitar acesso externo à API do Vector (vector top)

apiVersion: v1
kind: Service
metadata:
  name: vector-api
  namespace: vector
spec:
  type: LoadBalancer
  selector:
    app: vector
  ports:
    - name: api
      port: 8686
      targetPort: 8686

Aplicar:
kubectl apply -f vector-api.yaml


Obter URL:
kubectl get svc -n vector

📊 Usando o Vector Top

Instale o Vector localmente, depois rode:

vector top --url http://<ELB_DNS>:8686


🧪 Testando o pipeline

Gerar eventos CloudTrail manualmente:

aws s3 ls
aws ec2 describe-instances
aws iam list-users


Ver logs saindo pelo Vector:

kubectl logs -f deploy/vector -n vector


🛠️ Troubleshooting rápido
Vector não consome SQS

Veja se há erros:

kubectl logs deploy/vector -n vector | grep -i error


Verifique Role no pod:

kubectl exec -it deploy/vector -n vector -- curl http://169.254.169.254/latest/meta-data/iam/security-credentials/

API do Vector inacessível

Valide bind:

kubectl exec -it deploy/vector -n vector -- ss -lntp


📚 Referências

https://vector.dev
https://github.com/jtblin/kube2iam
AWS CloudTrail + S3 + SQS


destruir o cluster

eksctl delete cluster --region=us-east-2 --name=<NomeDoCluster>