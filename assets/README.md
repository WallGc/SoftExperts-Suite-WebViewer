# Ícone do SE Suite WebViewer

`se-suite-icon.png` é a versão com transparência do símbolo fornecido pelo usuário.
Foi preparada com a ferramenta nativa `image_gen`, em modo de edição com fundo transparente.
Não foi criada uma nova marca. A imagem de entrada era o símbolo azul em um fundo claro.

Prompt utilizado:

> Use case: background-extraction. Edit target: the user's latest attached image, the blue SE Suite emblem centered on a pale nearly white square. Remove only the entire pale background, including the pale interior void and the diagonal pale gaps. Output an actual transparent RGBA PNG cutout. Preserve the exact angular outlines, proportions, orientation, and the original dark navy and medium blue colors of the emblem. No redesign, no extra text, no shadow, no gradients, no frame or new shapes. Crop framing to a square with the emblem centered and occupying roughly 85 percent of the image width, leaving a modest transparent margin. Intended asset: Windows application icon.

`scripts/build-icon.ps1` converte o PNG em `icon.ico`, com tamanhos de 16 a 256 pixels,
e em `edge-extension/icon.png`, preservando a transparência. O ícone é aplicado ao app,
ao launcher, ao instalador, ao host nativo e à extensão.
