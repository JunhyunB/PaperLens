// Generated from sample-translation.json; same data, loadable over file://
window.__PAPERLENS_SAMPLE__ = {
  "paper": {
    "id": "2410.05512",
    "source": "arxiv-html",
    "arxivId": "2410.05512",
    "title": {
      "id": "p1",
      "sentences": [
        {
          "id": "p1-s1",
          "text": "Sparse Routing Attention for Efficient Long-Context Language Modeling"
        }
      ],
      "sourceId": null
    },
    "authors": [
      "Jiwon Park",
      "Elena Marsh",
      "Daniel Okafor",
      "Minseo Kang"
    ],
    "abstract": {
      "id": "p2",
      "sentences": [
        {
          "id": "p2-s1",
          "text": "Self-attention scales as ⟦m1⟧ in the sequence length, which makes long-context language modeling prohibitively expensive."
        },
        {
          "id": "p2-s2",
          "text": "We introduce Sparse Routing Attention (SRA), a content-based mechanism that lets each query attend only to a small set of key clusters selected by a learned router."
        },
        {
          "id": "p2-s3",
          "text": "SRA reduces the cost of attention to ⟦m2⟧ while preserving the ability to model arbitrary long-range dependencies."
        },
        {
          "id": "p2-s4",
          "text": "On language modeling benchmarks with contexts up to 128K tokens, SRA matches dense attention in perplexity and runs 3.1 times faster."
        }
      ],
      "sourceId": "abstract"
    },
    "sections": [
      {
        "id": "sec1",
        "level": 1,
        "number": "1",
        "heading": {
          "id": "p3",
          "sentences": [
            {
              "id": "p3-s1",
              "text": "Introduction"
            }
          ],
          "sourceId": null
        },
        "sourceId": "S1",
        "blocks": [
          {
            "type": "paragraph",
            "id": "p4",
            "sentences": [
              {
                "id": "p4-s1",
                "text": "Transformer language models have become the default architecture for a wide range of natural language tasks."
              },
              {
                "id": "p4-s2",
                "text": "Their central component, self-attention, compares every token with every other token in the input."
              },
              {
                "id": "p4-s3",
                "text": "This all-pairs comparison is what gives attention its flexibility, but it is also its main computational bottleneck."
              }
            ],
            "sourceId": "S1.p1"
          },
          {
            "type": "paragraph",
            "id": "p5",
            "sentences": [
              {
                "id": "p5-s1",
                "text": "Prior work reduces this cost with fixed sparsity patterns such as local windows or strided blocks."
              },
              {
                "id": "p5-s2",
                "text": "These patterns are chosen before training and do not depend on the content of the sequence."
              },
              {
                "id": "p5-s3",
                "text": "As a result, they often miss the few distant tokens that actually matter for a given query."
              }
            ],
            "sourceId": "S1.p2"
          },
          {
            "type": "list",
            "id": "list1",
            "ordered": false,
            "items": [
              {
                "id": "p6",
                "sentences": [
                  {
                    "id": "p6-s1",
                    "text": "We propose a learned router that assigns each query to a small number of key clusters."
                  }
                ],
                "sourceId": "S1.I1.i1.p1"
              },
              {
                "id": "p7",
                "sentences": [
                  {
                    "id": "p7-s1",
                    "text": "We show that the resulting attention has ⟦m2⟧ cost and admits an efficient GPU kernel."
                  }
                ],
                "sourceId": "S1.I1.i2.p1"
              },
              {
                "id": "p8",
                "sentences": [
                  {
                    "id": "p8-s1",
                    "text": "We evaluate SRA on three long-context benchmarks and release our code and checkpoints."
                  }
                ],
                "sourceId": "S1.I1.i3.p1"
              }
            ]
          }
        ]
      },
      {
        "id": "sec2",
        "level": 1,
        "number": "2",
        "heading": {
          "id": "p9",
          "sentences": [
            {
              "id": "p9-s1",
              "text": "Sparse Routing Attention"
            }
          ],
          "sourceId": null
        },
        "sourceId": "S2",
        "blocks": [
          {
            "type": "paragraph",
            "id": "p10",
            "sentences": [
              {
                "id": "p10-s1",
                "text": "Given a query ⟦m4⟧, standard attention computes a softmax over all keys and returns a weighted sum of the values, and SRA replaces the full key set with a routed subset ⟦m5⟧."
              },
              {
                "id": "p10-s2",
                "text": "The output is computed as follows."
              }
            ],
            "sourceId": "S2.p1"
          },
          {
            "type": "equation",
            "id": "eq1",
            "latex": "\\mathrm{SRA}(\\mathbf{q}_i) = \\sum_{j \\in \\mathcal{R}(\\mathbf{q}_i)} \\frac{\\exp\\left(\\mathbf{q}_i^\\top \\mathbf{k}_j / \\sqrt{d}\\right)}{\\sum_{l \\in \\mathcal{R}(\\mathbf{q}_i)} \\exp\\left(\\mathbf{q}_i^\\top \\mathbf{k}_l / \\sqrt{d}\\right)} \\, \\mathbf{v}_j",
            "number": "(1)"
          },
          {
            "type": "paragraph",
            "id": "p11",
            "sentences": [
              {
                "id": "p11-s1",
                "text": "Because the softmax is restricted to routed keys, gradients flow only through the selected clusters."
              },
              {
                "id": "p11-s2",
                "text": "This makes the router difficult to train from scratch, since unselected clusters never receive a learning signal."
              },
              {
                "id": "p11-s3",
                "text": "We address this with a temperature ⟦m6⟧ that is annealed from a high value to a low value during training."
              }
            ],
            "sourceId": "S2.p2"
          }
        ]
      },
      {
        "id": "sec2.1",
        "level": 2,
        "number": "2.1",
        "heading": {
          "id": "p12",
          "sentences": [
            {
              "id": "p12-s1",
              "text": "Routing Function"
            }
          ],
          "sourceId": null
        },
        "sourceId": "S2.SS1",
        "blocks": [
          {
            "type": "paragraph",
            "id": "p13",
            "sentences": [
              {
                "id": "p13-s1",
                "text": "We partition the keys into ⟦m8⟧ clusters with online k-means and keep one centroid per cluster."
              },
              {
                "id": "p13-s2",
                "text": "Each query is routed to the ⟦m3⟧ clusters whose centroids have the highest inner product with it."
              }
            ],
            "sourceId": "S2.SS1.p1"
          },
          {
            "type": "equation",
            "id": "eq2",
            "latex": "\\mathcal{R}(\\mathbf{q}_i) = \\bigcup_{c \\,\\in\\, \\mathrm{Top}_k\\left(\\mathbf{q}_i^\\top \\boldsymbol{\\mu}_1, \\dots, \\mathbf{q}_i^\\top \\boldsymbol{\\mu}_B\\right)} \\mathcal{C}_c",
            "number": null
          },
          {
            "type": "paragraph",
            "id": "p14",
            "sentences": [
              {
                "id": "p14-s1",
                "text": "Centroids are updated with an exponential moving average and are not trained by backpropagation."
              },
              {
                "id": "p14-s2",
                "text": "This keeps the routing decisions stable even when the attention weights change quickly early in training."
              }
            ],
            "sourceId": "S2.SS1.p2"
          },
          {
            "type": "code",
            "id": "code1",
            "text": "def route(q, centroids, k):\n    scores = q @ centroids.T          # (n, B)\n    top = scores.topk(k, dim=-1)       # k clusters per query\n    return top.indices"
          },
          {
            "type": "figure",
            "id": "fig1",
            "images": [
              "figures/fig1-1.svg"
            ],
            "label": "Figure 1",
            "caption": {
              "id": "p15",
              "sentences": [
                {
                  "id": "p15-s1",
                  "text": "Overview of Sparse Routing Attention."
                },
                {
                  "id": "p15-s2",
                  "text": "Each query is scored against the cluster centroids, and only the top-scoring clusters are attended; pruned clusters are skipped entirely."
                }
              ],
              "sourceId": "S2.F1"
            }
          }
        ]
      },
      {
        "id": "sec3",
        "level": 1,
        "number": "3",
        "heading": {
          "id": "p16",
          "sentences": [
            {
              "id": "p16-s1",
              "text": "Experiments"
            }
          ],
          "sourceId": null
        },
        "sourceId": "S3",
        "blocks": [
          {
            "type": "paragraph",
            "id": "p17",
            "sentences": [
              {
                "id": "p17-s1",
                "text": "We train 1.3B-parameter models on a 300B-token corpus with a context length of ⟦m7⟧."
              },
              {
                "id": "p17-s2",
                "text": "All models share the same tokenizer, optimizer, and learning rate schedule."
              },
              {
                "id": "p17-s3",
                "text": "We report perplexity on held-out data and decoding throughput on a single A100 GPU."
              }
            ],
            "sourceId": "S3.p1"
          },
          {
            "type": "table",
            "id": "tab1",
            "label": "Table 1",
            "caption": {
              "id": "p18",
              "sentences": [
                {
                  "id": "p18-s1",
                  "text": "Perplexity and throughput at 128K context."
                },
                {
                  "id": "p18-s2",
                  "text": "Lower perplexity is better."
                }
              ],
              "sourceId": "S3.T1"
            },
            "html": "<table class=\"ltx_tabular ltx_centering ltx_guessed_headers ltx_align_middle\" id=\"S3.T1.1\"><thead class=\"ltx_thead\"><tr class=\"ltx_tr\"><th class=\"ltx_td ltx_align_left ltx_th ltx_th_column ltx_border_r ltx_border_tt\">Model</th><th class=\"ltx_td ltx_align_center ltx_th ltx_th_column ltx_border_tt\">Complexity</th><th class=\"ltx_td ltx_align_right ltx_th ltx_th_column ltx_border_tt\">PPL</th><th class=\"ltx_td ltx_align_right ltx_th ltx_th_column ltx_border_tt\">Throughput (tok/s)</th></tr></thead><tbody class=\"ltx_tbody\"><tr class=\"ltx_tr\"><td class=\"ltx_td ltx_align_left ltx_border_r ltx_border_t\">Dense attention</td><td class=\"ltx_td ltx_align_center ltx_border_t\"><math xmlns=\"http://www.w3.org/1998/Math/MathML\" alttext=\"O(n^{2})\" class=\"ltx_Math\" display=\"inline\"><semantics><mrow><mi>O</mi><mo stretchy=\"false\">(</mo><msup><mi>n</mi><mn>2</mn></msup><mo stretchy=\"false\">)</mo></mrow><annotation encoding=\"application/x-tex\">O(n^{2})</annotation></semantics></math></td><td class=\"ltx_td ltx_align_right ltx_border_t\">8.41</td><td class=\"ltx_td ltx_align_right ltx_border_t\">1,920</td></tr><tr class=\"ltx_tr\"><td class=\"ltx_td ltx_align_left ltx_border_r\">Sliding window</td><td class=\"ltx_td ltx_align_center\">O(nw)</td><td class=\"ltx_td ltx_align_right\">9.07</td><td class=\"ltx_td ltx_align_right\">6,240</td></tr><tr class=\"ltx_tr\"><td class=\"ltx_td ltx_align_left ltx_border_r ltx_border_bb\">SRA (ours)</td><td class=\"ltx_td ltx_align_center ltx_border_bb\">O(n&#8730;n)</td><td class=\"ltx_td ltx_align_right ltx_border_bb\"><span class=\"ltx_text ltx_font_bold\">8.43</span></td><td class=\"ltx_td ltx_align_right ltx_border_bb\"><span class=\"ltx_text ltx_font_bold\">5,950</span></td></tr></tbody></table>"
          },
          {
            "type": "paragraph",
            "id": "p19",
            "sentences": [
              {
                "id": "p19-s1",
                "text": "SRA reaches the perplexity of dense attention within 0.02 points while decoding more than three times faster."
              },
              {
                "id": "p19-s2",
                "text": "Sliding-window attention is slightly faster than SRA but loses 0.66 points of perplexity."
              }
            ],
            "sourceId": "S3.p2"
          },
          {
            "type": "paragraph",
            "id": "p20",
            "sentences": [
              {
                "id": "p20-s1",
                "text": "The gap between SRA and the sliding-window baseline grows with context length."
              },
              {
                "id": "p20-s2",
                "text": "We attribute this to retrieval-style dependencies that a fixed window cannot reach."
              }
            ],
            "sourceId": "S3.p3"
          }
        ]
      }
    ],
    "inlineMath": {
      "m1": "O(n^2)",
      "m2": "O(n\\sqrt{n})",
      "m3": "k",
      "m4": "\\mathbf{q}_i",
      "m5": "\\mathcal{R}(\\mathbf{q}_i)",
      "m6": "\\tau",
      "m7": "n = 128\\text{K}",
      "m8": "B"
    },
    "meta": {
      "fetchedAt": "2026-11-03T09:12:44Z",
      "extractorVersion": "html-2.0.0",
      "sourceURL": "https://arxiv.org/html/2410.05512v1",
      "pdfPath": null,
      "published": "2024-10-07T17:59:01Z",
      "note": "Fictional sample paper for the PaperLens reader fixture."
    }
  },
  "translation": {
    "targetLanguage": "ko",
    "paragraphs": {
      "p1": {
        "paragraphId": "p1",
        "sourceHash": "sha256:p1-fixture",
        "status": "done",
        "alignment": "sentence",
        "sentences": [
          {
            "src": [
              "p1-s1"
            ],
            "ko": "장문맥 언어 모델링을 위한 효율적인 Sparse Routing Attention"
          }
        ],
        "provider": "claude-cli",
        "model": "claude-sonnet-4-6",
        "promptVersion": "v2-1",
        "error": null,
        "updatedAt": "2026-11-03T09:20:00Z"
      },
      "p2": {
        "paragraphId": "p2",
        "sourceHash": "sha256:p2-fixture",
        "status": "done",
        "alignment": "sentence",
        "sentences": [
          {
            "src": [
              "p2-s1"
            ],
            "ko": "Self-attention(셀프 어텐션)은 시퀀스 길이에 대해 ⟦m1⟧로 증가하므로, 장문맥 언어 모델링의 비용이 감당하기 어려울 만큼 커진다."
          },
          {
            "src": [
              "p2-s2"
            ],
            "ko": "본 논문은 학습된 router(라우터)가 선택한 소수의 key cluster(키 클러스터)에만 각 query(쿼리)가 attend하도록 하는 내용 기반 메커니즘인 Sparse Routing Attention(SRA)을 제안한다."
          },
          {
            "src": [
              "p2-s3"
            ],
            "ko": "SRA는 임의의 장거리 의존성을 모델링하는 능력을 유지하면서 attention 비용을 ⟦m2⟧로 줄인다."
          },
          {
            "src": [
              "p2-s4"
            ],
            "ko": "최대 128K 토큰 문맥의 언어 모델링 벤치마크에서 SRA는 perplexity(퍼플렉서티) 측면에서 dense attention과 대등하면서도 3.1배 빠르게 동작한다."
          }
        ],
        "provider": "claude-cli",
        "model": "claude-sonnet-4-6",
        "promptVersion": "v2-1",
        "error": null,
        "updatedAt": "2026-11-03T09:20:00Z"
      },
      "p3": {
        "paragraphId": "p3",
        "sourceHash": "sha256:p3-fixture",
        "status": "done",
        "alignment": "sentence",
        "sentences": [
          {
            "src": [
              "p3-s1"
            ],
            "ko": "서론"
          }
        ],
        "provider": "claude-cli",
        "model": "claude-sonnet-4-6",
        "promptVersion": "v2-1",
        "error": null,
        "updatedAt": "2026-11-03T09:20:00Z"
      },
      "p4": {
        "paragraphId": "p4",
        "sourceHash": "sha256:p4-fixture",
        "status": "done",
        "alignment": "sentence",
        "sentences": [
          {
            "src": [
              "p4-s1"
            ],
            "ko": "Transformer 언어 모델은 다양한 자연어 처리 과제에서 사실상 표준 아키텍처가 되었다."
          },
          {
            "src": [
              "p4-s2"
            ],
            "ko": "그 핵심 구성 요소인 self-attention은 입력의 모든 토큰을 다른 모든 토큰과 비교한다."
          },
          {
            "src": [
              "p4-s3"
            ],
            "ko": "이러한 전체 쌍 비교가 attention의 유연성을 만들어 내지만, 동시에 가장 큰 계산 병목이기도 하다."
          }
        ],
        "provider": "claude-cli",
        "model": "claude-sonnet-4-6",
        "promptVersion": "v2-1",
        "error": null,
        "updatedAt": "2026-11-03T09:20:00Z"
      },
      "p5": {
        "paragraphId": "p5",
        "sourceHash": "sha256:p5-fixture",
        "status": "done",
        "alignment": "sentence",
        "sentences": [
          {
            "src": [
              "p5-s1",
              "p5-s2"
            ],
            "ko": "기존 연구는 local window(지역 윈도우)나 strided block(간격 블록)처럼 학습 전에 정해지고 시퀀스 내용과 무관한 고정 sparsity pattern(희소 패턴)으로 이 비용을 줄였다."
          },
          {
            "src": [
              "p5-s3"
            ],
            "ko": "그 결과, 주어진 query에 실제로 중요한 소수의 먼 토큰을 놓치는 경우가 많다."
          }
        ],
        "provider": "claude-cli",
        "model": "claude-sonnet-4-6",
        "promptVersion": "v2-1",
        "error": null,
        "updatedAt": "2026-11-03T09:20:00Z"
      },
      "p6": {
        "paragraphId": "p6",
        "sourceHash": "sha256:p6-fixture",
        "status": "done",
        "alignment": "sentence",
        "sentences": [
          {
            "src": [
              "p6-s1"
            ],
            "ko": "각 query를 소수의 key cluster에 할당하는 학습 가능한 router를 제안한다."
          }
        ],
        "provider": "claude-cli",
        "model": "claude-sonnet-4-6",
        "promptVersion": "v2-1",
        "error": null,
        "updatedAt": "2026-11-03T09:20:00Z"
      },
      "p7": {
        "paragraphId": "p7",
        "sourceHash": "sha256:p7-fixture",
        "status": "done",
        "alignment": "sentence",
        "sentences": [
          {
            "src": [
              "p7-s1"
            ],
            "ko": "이렇게 얻은 attention의 비용이 ⟦m2⟧임을 보이고, 효율적인 GPU kernel(커널) 구현이 가능함을 보인다."
          }
        ],
        "provider": "claude-cli",
        "model": "claude-sonnet-4-6",
        "promptVersion": "v2-1",
        "error": null,
        "updatedAt": "2026-11-03T09:20:00Z"
      },
      "p8": {
        "paragraphId": "p8",
        "sourceHash": "sha256:p8-fixture",
        "status": "done",
        "alignment": "sentence",
        "sentences": [
          {
            "src": [
              "p8-s1"
            ],
            "ko": "세 가지 장문맥 벤치마크에서 SRA를 평가하고, 코드와 체크포인트를 공개한다."
          }
        ],
        "provider": "claude-cli",
        "model": "claude-sonnet-4-6",
        "promptVersion": "v2-1",
        "error": null,
        "updatedAt": "2026-11-03T09:20:00Z"
      },
      "p9": {
        "paragraphId": "p9",
        "sourceHash": "sha256:p9-fixture",
        "status": "done",
        "alignment": "sentence",
        "sentences": [
          {
            "src": [
              "p9-s1"
            ],
            "ko": "Sparse Routing Attention"
          }
        ],
        "provider": "claude-cli",
        "model": "claude-sonnet-4-6",
        "promptVersion": "v2-1",
        "error": null,
        "updatedAt": "2026-11-03T09:20:00Z"
      },
      "p10": {
        "paragraphId": "p10",
        "sourceHash": "sha256:p10-fixture",
        "status": "done",
        "alignment": "sentence",
        "sentences": [
          {
            "src": [
              "p10-s1"
            ],
            "ko": "query ⟦m4⟧가 주어지면 표준 attention은 모든 key에 대해 softmax를 계산하고 value(값)의 가중합을 반환한다."
          },
          {
            "src": [
              "p10-s1"
            ],
            "ko": "SRA는 전체 key 집합을 라우팅된 부분집합 ⟦m5⟧로 대체한다."
          },
          {
            "src": [
              "p10-s2"
            ],
            "ko": "출력은 다음과 같이 계산된다."
          }
        ],
        "provider": "claude-cli",
        "model": "claude-sonnet-4-6",
        "promptVersion": "v2-1",
        "error": null,
        "updatedAt": "2026-11-03T09:20:00Z"
      },
      "p11": {
        "paragraphId": "p11",
        "sourceHash": "sha256:p11-fixture",
        "status": "done",
        "alignment": "paragraph",
        "sentences": [
          {
            "src": [
              "p11-s1",
              "p11-s2"
            ],
            "ko": "softmax가 라우팅된 key로 제한되므로 gradient(기울기)는 선택된 cluster를 통해서만 흐르고, 선택되지 않은 cluster는 학습 신호를 전혀 받지 못해 router를 처음부터 학습하기 어렵다."
          },
          {
            "src": [
              "p11-s3"
            ],
            "ko": "이를 해결하기 위해 학습 동안 높은 값에서 낮은 값으로 annealing(어닐링)되는 temperature(온도) ⟦m6⟧를 도입한다."
          }
        ],
        "provider": "claude-cli",
        "model": "claude-sonnet-4-6",
        "promptVersion": "v2-1",
        "error": null,
        "updatedAt": "2026-11-03T09:20:00Z"
      },
      "p12": {
        "paragraphId": "p12",
        "sourceHash": "sha256:p12-fixture",
        "status": "done",
        "alignment": "sentence",
        "sentences": [
          {
            "src": [
              "p12-s1"
            ],
            "ko": "라우팅 함수"
          }
        ],
        "provider": "claude-cli",
        "model": "claude-sonnet-4-6",
        "promptVersion": "v2-1",
        "error": null,
        "updatedAt": "2026-11-03T09:20:00Z"
      },
      "p13": {
        "paragraphId": "p13",
        "sourceHash": "sha256:p13-fixture",
        "status": "done",
        "alignment": "sentence",
        "sentences": [
          {
            "src": [
              "p13-s1"
            ],
            "ko": "online k-means로 key를 ⟦m8⟧개의 cluster로 분할하고, cluster마다 하나의 centroid(중심점)를 유지한다."
          },
          {
            "src": [
              "p13-s2"
            ],
            "ko": "각 query는 자신과의 내적이 가장 큰 centroid를 가진 ⟦m3⟧개의 cluster로 라우팅된다."
          }
        ],
        "provider": "claude-cli",
        "model": "claude-sonnet-4-6",
        "promptVersion": "v2-1",
        "error": null,
        "updatedAt": "2026-11-03T09:20:00Z"
      },
      "p14": {
        "paragraphId": "p14",
        "sourceHash": "sha256:p14-fixture",
        "status": "failed",
        "alignment": "sentence",
        "sentences": [],
        "provider": "claude-cli",
        "model": "claude-sonnet-4-6",
        "promptVersion": "v2-1",
        "error": "TIMEOUT",
        "updatedAt": "2026-11-03T09:20:00Z"
      },
      "p15": {
        "paragraphId": "p15",
        "sourceHash": "sha256:p15-fixture",
        "status": "done",
        "alignment": "sentence",
        "sentences": [
          {
            "src": [
              "p15-s1"
            ],
            "ko": "Sparse Routing Attention의 개요."
          },
          {
            "src": [
              "p15-s2"
            ],
            "ko": "각 query는 cluster centroid와의 점수로 평가되며, 점수가 가장 높은 cluster에만 attend하고 제외된 cluster는 완전히 건너뛴다."
          }
        ],
        "provider": "claude-cli",
        "model": "claude-sonnet-4-6",
        "promptVersion": "v2-1",
        "error": null,
        "updatedAt": "2026-11-03T09:20:00Z"
      },
      "p16": {
        "paragraphId": "p16",
        "sourceHash": "sha256:p16-fixture",
        "status": "done",
        "alignment": "sentence",
        "sentences": [
          {
            "src": [
              "p16-s1"
            ],
            "ko": "실험"
          }
        ],
        "provider": "claude-cli",
        "model": "claude-sonnet-4-6",
        "promptVersion": "v2-1",
        "error": null,
        "updatedAt": "2026-11-03T09:20:00Z"
      },
      "p17": {
        "paragraphId": "p17",
        "sourceHash": "sha256:p17-fixture",
        "status": "done",
        "alignment": "sentence",
        "sentences": [
          {
            "src": [
              "p17-s1"
            ],
            "ko": "300B 토큰 코퍼스에서 문맥 길이 ⟦m7⟧로 1.3B 파라미터 모델을 학습한다."
          },
          {
            "src": [
              "p17-s2"
            ],
            "ko": "모든 모델은 동일한 tokenizer(토크나이저), optimizer(옵티마이저), learning rate schedule(학습률 스케줄)을 사용한다."
          },
          {
            "src": [
              "p17-s3"
            ],
            "ko": "held-out 데이터의 perplexity와 단일 A100 GPU에서의 디코딩 처리량을 보고한다."
          }
        ],
        "provider": "claude-cli",
        "model": "claude-sonnet-4-6",
        "promptVersion": "v2-1",
        "error": null,
        "updatedAt": "2026-11-03T09:20:00Z"
      },
      "p18": {
        "paragraphId": "p18",
        "sourceHash": "sha256:p18-fixture",
        "status": "done",
        "alignment": "sentence",
        "sentences": [
          {
            "src": [
              "p18-s1"
            ],
            "ko": "128K 문맥에서의 perplexity와 처리량."
          },
          {
            "src": [
              "p18-s2"
            ],
            "ko": "perplexity는 낮을수록 좋다."
          }
        ],
        "provider": "claude-cli",
        "model": "claude-sonnet-4-6",
        "promptVersion": "v2-1",
        "error": null,
        "updatedAt": "2026-11-03T09:20:00Z"
      }
    }
  }
};
