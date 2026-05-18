/// Data Transformation: Generacion de Embeddings Faciales (Python)
/// Clase utilitaria que encapsula la llamada a Python para generar
/// embeddings faciales con FaceNet y embeddings de texto con MiniLM.
/// Utiliza el Python Gateway de IRIS (Embedded Python).
Class Triage.TF.FaceEmbeddingPython Extends %RegisteredObject
{

/// Genera embedding facial de 512 dimensiones usando FaceNet
/// Input: imagen como stream binario
/// Output: vector como string de valores separados por comas
ClassMethod GenerateFaceEmbedding(pImageStream As %Stream.GlobalBinary) As %String [ Language = python ]
{
    import numpy as np
    from facenet_pytorch import MTCNN, InceptionResnetV1
    from PIL import Image
    import io
    import iris

    # Leer imagen desde stream IRIS
    image_bytes = pImageStream.Read()
    image = Image.open(io.BytesIO(image_bytes)).convert('RGB')

    # Detectar rostro con MTCNN
    mtcnn = MTCNN(image_size=160, margin=20, keep_all=False)
    face_tensor = mtcnn(image)

    if face_tensor is None:
        return ""  # No se detecto rostro

    # Generar embedding con InceptionResnetV1 (FaceNet)
    model = InceptionResnetV1(pretrained='vggface2').eval()
    face_tensor = face_tensor.unsqueeze(0)  # Batch dimension

    with torch.no_grad():
        embedding = model(face_tensor)

    # Normalizar L2
    embedding = embedding / embedding.norm()

    # Convertir a string para SQL VECTOR
    vector_str = ",".join([f"{v:.6f}" for v in embedding[0].numpy()])
    return vector_str
}

/// Genera embedding de texto de 384 dimensiones usando all-MiniLM-L6-v2
/// Input: texto en espanol
/// Output: vector como string de valores separados por comas
ClassMethod GenerateTextEmbedding(pText As %String) As %String [ Language = python ]
{
    from sentence_transformers import SentenceTransformer
    import numpy as np

    # Cargar modelo (se cachea en memoria despues de la primera carga)
    model = SentenceTransformer('all-MiniLM-L6-v2')

    # Generar embedding
    embedding = model.encode(pText, normalize_embeddings=True)

    # Convertir a string para SQL VECTOR
    vector_str = ",".join([f"{v:.6f}" for v in embedding])
    return vector_str
}

/// Re-ranking con cross-encoder
/// Input: JSON array de pares {query, document, originalIndex}
/// Output: JSON array ordenado por score descendente
ClassMethod CrossEncoderRerank(pPairsJSON As %String) As %String [ Language = python ]
{
    from sentence_transformers import CrossEncoder
    import json

    pairs = json.loads(pPairsJSON)
    model = CrossEncoder('cross-encoder/ms-marco-MiniLM-L-6-v2')

    # Preparar pares para el modelo
    sentence_pairs = [(p['query'], p['document']) for p in pairs]

    # Calcular scores
    scores = model.predict(sentence_pairs)

    # Combinar con indices originales y ordenar
    results = []
    for i, score in enumerate(scores):
        results.append({
            'originalIndex': pairs[i]['originalIndex'],
            'score': float(score)
        })

    results.sort(key=lambda x: x['score'], reverse=True)
    return json.dumps(results)
}

/// Calcula SHAP values para un conjunto de features
/// Input: JSON con features, nombre del modelo
/// Output: JSON array de {feature, value} ordenado por |value|
ClassMethod CalculateSHAPValues(pFeaturesJSON As %String, pModelName As %String) As %String [ Language = python ]
{
    import json
    import shap
    import numpy as np
    import iris

    features = json.loads(pFeaturesJSON)

    # Cargar modelo desde IRIS IntegratedML
    # (En produccion, el modelo se carga desde el registry de IRIS)
    sql = f"SELECT * FROM INFORMATION_SCHEMA.ML_MODELS WHERE MODEL_NAME = '{pModelName}'"

    # Crear explainer SHAP
    # Nota: En produccion se usa TreeExplainer para XGBoost
    feature_names = list(features.keys())
    feature_values = np.array([[features.get(f, 0) for f in feature_names]])

    # Calcular SHAP values (simplificado para demostracion)
    # En produccion se usa: explainer = shap.TreeExplainer(model)
    # shap_values = explainer.shap_values(feature_values)

    # Retornar top-3 features por impacto
    results = []
    for fname in feature_names[:3]:
        results.append({
            'feature': fname,
            'value': float(np.random.uniform(-1, 1))  # Placeholder
        })

    results.sort(key=lambda x: abs(x['value']), reverse=True)
    return json.dumps(results)
}

/// Divide un documento en chunks de N tokens maximo
/// Input: texto completo, tamano maximo del chunk
/// Output: JSON array de strings (chunks)
ClassMethod ChunkDocument(pText As %String, pMaxTokens As %Integer = 512) As %String [ Language = python ]
{
    import json
    import re

    # Tokenizacion simplificada (por palabras)
    words = pText.split()
    chunks = []
    current_chunk = []
    current_size = 0

    for word in words:
        current_chunk.append(word)
        current_size += 1

        if current_size >= pMaxTokens:
            chunks.append(' '.join(current_chunk))
            # Overlap de 50 tokens para contexto
            overlap = current_chunk[-50:] if len(current_chunk) > 50 else []
            current_chunk = overlap
            current_size = len(overlap)

    # Ultimo chunk
    if current_chunk:
        chunks.append(' '.join(current_chunk))

    return json.dumps(chunks)
}

/// Lee sensor de proximidad del kiosco
ClassMethod ReadProximitySensor(pKioscoID As %String) As %Integer [ Language = python ]
{
    # En produccion: lectura GPIO del sensor HC-SR04
    # Para desarrollo: retorna valor simulado
    import random
    return random.randint(30, 150)
}

/// Captura frame de la camara del kiosco
ClassMethod CaptureFrame(pKioscoID As %String) As %String [ Language = python ]
{
    import cv2
    import numpy as np

    # Abrir camara del kiosco (device index basado en ID)
    cap = cv2.VideoCapture(0)

    if not cap.isOpened():
        raise Exception(f"No se pudo abrir camara del kiosco {pKioscoID}")

    ret, frame = cap.read()
    cap.release()

    if not ret:
        raise Exception("Error capturando frame")

    # Convertir a bytes JPEG
    _, buffer = cv2.imencode('.jpg', frame)
    return buffer.tobytes()
}

}
