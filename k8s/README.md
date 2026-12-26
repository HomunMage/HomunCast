## Kubernetes

### create namespace
```bash
kubectl apply -f namespace/homun-cast.yaml
```

### apply secrets and configmaps
```bash
kubectl apply -f secrets/
kubectl apply -f configmaps/
```

### prepare for https

use ssl key, pem
```bash
kubectl create secret tls yourdomain-tls-secret \
  --key yourdomain.com.key \
  --cert yourdomain.com.pem \
  -n homun-cast
```

in ```vite.config.ts``` add yourdomain
```javascript
allowedHosts: [
    'localhost',
    '127.0.0.1',
    'yourdomain.com',
],
```

### build and push to local registry
```bash
docker compose build
docker tag homun-cast-frontend:latest 127.0.0.1:7000/homun-cast-frontend:latest
docker push 127.0.0.1:7000/homun-cast-frontend:latest
docker tag homun-cast-backend:latest 127.0.0.1:7000/homun-cast-backend:latest
docker push 127.0.0.1:7000/homun-cast-backend:latest
```

### deploy by k8s
```bash
kubectl create -f .
```

### Debug
restart:
```bash
kubectl rollout restart deployment/frontend-deployment -n homun-cast
kubectl rollout restart deployment/backend-deployment -n homun-cast

```

local dev or test
```bash
kubectl port-forward service/frontend-service 3000:3000 -n homun-cast
kubectl port-forward service/backend-service 5000:5000 -n homun-cast
```
