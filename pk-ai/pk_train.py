#!/usr/bin/env python3
"""
校场 PK BC 训练：64→64→N MLP，交叉熵损失，只在掩码允许的动作上计算 loss。
支持置信度阈值、早停、学习率调度。导出兼容 JS pk-policy.json 格式。
"""
import json
import os
import argparse
import numpy as np
import torch
import torch.nn as nn
import torch.optim as optim
from torch.utils.data import DataLoader, TensorDataset
from typing import Dict, Any, Tuple, List

ACTIONS = ['wait', 'up', 'down', 'left', 'right', 'j', 'kj',
           'skill1', 'skill2', 'skill3', 'skill4', 'skill5', 'skill6']

class PolicyNet(nn.Module):
    def __init__(self, input_dim: int, hidden: List[int], output_dim: int, dropout: float = 0.1):
        super().__init__()
        layers = []
        prev = input_dim
        for h in hidden:
            layers.append(nn.Linear(prev, h))
            layers.append(nn.LayerNorm(h))
            layers.append(nn.Tanh())
            layers.append(nn.Dropout(dropout))
            prev = h
        layers.append(nn.Linear(prev, output_dim))
        self.net = nn.Sequential(*layers)

    def forward(self, x):
        return self.net(x)

def masked_cross_entropy(logits: torch.Tensor, targets: torch.Tensor, masks: torch.Tensor) -> torch.Tensor:
    """只在掩码允许的动作上计算交叉熵：将非法动作 logit 置 -inf 再 softmax"""
    # logits: [B, 13], masks: [B, 13] bool
    masked_logits = logits.masked_fill(~masks, -1e9)
    log_probs = torch.log_softmax(masked_logits, dim=1)
    loss = -log_probs[torch.arange(logits.size(0)), targets].mean()
    return loss

def accuracy(logits: torch.Tensor, targets: torch.Tensor, masks: torch.Tensor) -> float:
    masked_logits = logits.masked_fill(~masks, -1e9)
    preds = masked_logits.argmax(dim=1)
    return (preds == targets).float().mean().item()

def train_epoch(model, loader, optimizer, device):
    model.train()
    total_loss = 0.0
    total_acc = 0.0
    total = 0
    for feat, act, mask in loader:
        feat = feat.to(device)
        act = act.to(device)
        mask = mask.to(device)
        optimizer.zero_grad()
        logits = model(feat)
        loss = masked_cross_entropy(logits, act, mask)
        loss.backward()
        torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0)
        optimizer.step()
        total_loss += loss.item() * feat.size(0)
        total_acc += accuracy(logits, act, mask) * feat.size(0)
        total += feat.size(0)
    return total_loss / total, total_acc / total

@torch.no_grad()
def eval_epoch(model, loader, device):
    model.eval()
    total_loss = 0.0
    total_acc = 0.0
    total = 0
    for feat, act, mask in loader:
        feat = feat.to(device)
        act = act.to(device)
        mask = mask.to(device)
        logits = model(feat)
        loss = masked_cross_entropy(logits, act, mask)
        total_loss += loss.item() * feat.size(0)
        total_acc += accuracy(logits, act, mask) * feat.size(0)
        total += feat.size(0)
    return total_loss / total, total_acc / total

def export_policy(model: PolicyNet, input_dim: int, hidden: List[int],
                  threshold: float, metadata: Dict, out_path: str):
    """导出为 JS pk-policy.js 兼容的 JSON（权重转列表、tanh 激活）"""
    model.eval()
    layers = []
    for module in model.net:
        if isinstance(module, nn.Linear):
            w = module.weight.detach().cpu().numpy().T  # [out, in] -> [in, out] 供 JS 行优先
            b = module.bias.detach().cpu().numpy()
            layers.append({'w': w.tolist(), 'b': b.tolist()})
    payload = {
        'version': 1,
        'featureVersion': 3,
        'actionVersion': 1,
        'kind': 'bc',
        'actions': ACTIONS,
        'input': input_dim,
        'hidden': hidden[-1] if hidden else 64,
        'threshold': threshold,
        'layers': layers,
        'metadata': metadata
    }
    os.makedirs(os.path.dirname(out_path) or '.', exist_ok=True)
    with open(out_path, 'w', encoding='utf-8') as f:
        json.dump(payload, f, separators=(',', ':'))
    print(f"[pk_train] 策略已导出 {out_path} (threshold={threshold})")

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--data', default='data/pk_dataset.npz')
    parser.add_argument('--out', default='../ElectronHost/data/pk-policy.json')
    parser.add_argument('--hidden', default='64,64')
    parser.add_argument('--epochs', type=int, default=50)
    parser.add_argument('--batch', type=int, default=512)
    parser.add_argument('--lr', type=float, default=3e-4)
    parser.add_argument('--wd', type=float, default=1e-4)
    parser.add_argument('--threshold', type=float, default=0.5)
    parser.add_argument('--patience', type=int, default=8)
    parser.add_argument('--device', default='cuda' if torch.cuda.is_available() else 'cpu')
    parser.add_argument('--seed', type=int, default=42)
    args = parser.parse_args()

    torch.manual_seed(args.seed)
    np.random.seed(args.seed)

    # 加载数据
    data = np.load(args.data, allow_pickle=True)
    train_feat = torch.from_numpy(data['train_features'])
    train_act = torch.from_numpy(data['train_actions'])
    train_mask = torch.from_numpy(data['train_masks'])
    val_feat = torch.from_numpy(data['val_features'])
    val_act = torch.from_numpy(data['val_actions'])
    val_mask = torch.from_numpy(data['val_masks'])

    input_dim = train_feat.shape[1]
    hidden = [int(x) for x in args.hidden.split(',')]
    output_dim = len(ACTIONS)

    train_ds = TensorDataset(train_feat, train_act, train_mask)
    val_ds = TensorDataset(val_feat, val_act, val_mask)
    train_loader = DataLoader(train_ds, batch_size=args.batch, shuffle=True, num_workers=0)
    val_loader = DataLoader(val_ds, batch_size=args.batch, shuffle=False, num_workers=0)

    model = PolicyNet(input_dim, hidden, output_dim).to(args.device)
    optimizer = optim.AdamW(model.parameters(), lr=args.lr, weight_decay=args.wd)
    scheduler = optim.lr_scheduler.CosineAnnealingLR(optimizer, T_max=args.epochs)

    best_val_acc = 0.0
    best_state = None
    patience = 0

    print(f"[pk_train] 开始训练：input={input_dim}, hidden={hidden}, output={output_dim}, device={args.device}")
    print(f"  训练样本 {len(train_ds)}, 验证样本 {len(val_ds)}")

    for epoch in range(1, args.epochs + 1):
        tr_loss, tr_acc = train_epoch(model, train_loader, optimizer, args.device)
        val_loss, val_acc = eval_epoch(model, val_loader, args.device)
        scheduler.step()

        improved = val_acc > best_val_acc + 1e-4
        if improved:
            best_val_acc = val_acc
            best_state = {k: v.cpu().clone() for k, v in model.state_dict().items()}
            patience = 0
        else:
            patience += 1

        print(f"  Epoch {epoch:3d}: train_loss={tr_loss:.4f} acc={tr_acc:.4f} | "
              f"val_loss={val_loss:.4f} acc={val_acc:.4f} {'*' if improved else ''}")

        if patience >= args.patience:
            print(f"  Early stopping at epoch {epoch}")
            break

    if best_state:
        model.load_state_dict(best_state)
    print(f"[pk_train] 最佳验证准确率: {best_val_acc:.4f}")

    metadata = {
        'train_samples': int(len(train_ds)),
        'val_samples': int(len(val_ds)),
        'best_val_acc': best_val_acc,
        'epochs_trained': epoch,
        'hidden': hidden,
        'threshold': args.threshold
    }
    export_policy(model, input_dim, hidden, args.threshold, metadata, args.out)

if __name__ == '__main__':
    main()