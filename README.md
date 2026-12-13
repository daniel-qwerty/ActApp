# Acta para macOS

Acta es una app nativa en SwiftUI para reuniones presenciales y en línea. Muestra los subtítulos en tarjetas con marcas de tiempo y traducción al español o al inglés durante la conversación. Con Whisper, la traducción aparece debajo del fragmento original. Desactiva **Seguir en vivo** para leer una tarjeta anterior. Al terminar, genera la transcripción original y ambas versiones traducidas, un resumen, decisiones, tareas y una sección **Para mí** con referencias a la conversación.

## Abrir la app

Se requiere macOS 15 o posterior. Abre `dist/Acta.app` y elige **Ver un acta de ejemplo** para explorar la interfaz sin configurar servicios.

Para compilar desde el código, utiliza Swift 6.2 o posterior con el SDK de macOS de Xcode:

```sh
./Scripts/build-app.sh
open dist/Acta.app
```

El script compila y empaqueta whisper.cpp, descarga y comprueba el modelo multilingüe base cuantizado en la primera compilación, y aplica una firma ad hoc para ejecución local. El paquete resultante incluye el motor y el modelo.

## Grabar una reunión

1. Abre **Ajustes** y elige el proveedor en **Traducción y resumen** y en **Audio y subtítulos**. Pega cada clave en el campo que aparece debajo de su proveedor y pulsa **Guardar**. Puedes usar OpenAI para ambos o combinar servicios.
2. Añade tu nombre, alias, proyectos o responsabilidades para que **Para mí** pueda encontrar menciones, preguntas, encargos y discusiones relevantes.
3. Selecciona **Micrófono** para una reunión presencial o **Micrófono y audio del Mac** para una reunión en línea. macOS pedirá permiso de micrófono y, en el segundo modo, permiso para capturar solo el audio del sistema mediante Core Audio. Si el Mac reproduce sonido pero aparece **Esperando audio del Mac**, habilita la copia actual de Acta en Ajustes del Sistema › Privacidad y seguridad › Grabación de pantalla y audio del sistema › Solo grabación de audio del sistema. Cierra y vuelve a abrir Acta tras cambiar el permiso. Usa auriculares para reducir el eco.
4. En **Nueva reunión**, elige el idioma de los subtítulos traducidos, confirma el permiso de los participantes y pulsa **Iniciar reunión** en la barra inferior. Si falta una clave, ese botón abre **Ajustes**. Pulsa **Finalizar** para generar el acta. El historial permite abrirla y exportarla como Markdown.

La transcripción conserva la identificación de origen **Micrófono** y **Audio del Mac** para reuniones en línea. Haz clic en una etiqueta del acta para asignarle un nombre. El texto hablado por varias personas en un mismo canal comparte la etiqueta de ese canal.

## Barra de menús y subtítulos flotantes

Con Acta abierta, pulsa el icono de onda en la barra de menús de macOS. Desde ahí puedes elegir la fuente de audio y el idioma de traducción, confirmar el permiso de los participantes e iniciar o finalizar una reunión.

**Mostrar subtítulos flotantes al iniciar** abre un panel con la traducción más reciente al grabar desde la barra. Puedes moverlo, cambiar su tamaño y mostrarlo u ocultarlo desde el menú de Acta o desde la ventana de grabación. Cerrar el panel permite seguir grabando.

## Proveedores de IA

| Ajuste | Opciones |
| --- | --- |
| Audio | **Whisper local** transcribe en el Mac y presenta subtítulos al detectar una pausa breve o al completar hasta 3,2 segundos de audio. **OpenAI** traduce directamente el audio en vivo. |
| Texto | **OpenAI**, **DeepSeek**, **Claude** o **API compatible con OpenAI** para la traducción bilingüe y el resumen del acta. |

Para usar Acta sin servicios en la nube, elige **Whisper local** en audio y un modelo local de **Ollama** en texto. Whisper usa el modelo incluido y prescinde de una clave de audio. El idioma se detecta por tramo. Si una frase mezcla inglés y español, la precisión puede variar.

El campo **ID del modelo** de cada proveedor integrado admite un modelo alternativo. Si lo dejas vacío, Acta usa `gpt-6-luna`, `deepseek-flash` o `claude-haiku-5-5`, según el proveedor. El modelo debe admitir el formato de salida de su proveedor y tener contexto suficiente para la reunión.

Para un servidor compatible con **Chat Completions**, escribe la URL base o la URL completa de `/chat/completions` y el ID del modelo. La clave es opcional. Por ejemplo, con [Ollama](https://docs.ollama.com/api/openai-compatibility) local puedes usar `http://localhost:11434/v1` y el ID de un modelo instalado. La configuración HTTP se limita a la máquina local.

## Datos y recuperación

- Las claves se guardan en el Llavero. La captura se inicia desde la ventana de Acta. La grabación, el acta y el perfil de la reunión se guardan en `~/Library/Application Support/Acta`.
- Con **Whisper local**, la grabación se procesa en el Mac. Con **OpenAI** como proveedor de audio, se envía a su API. El proveedor de texto recibe la transcripción y, para el resumen, el perfil configurado para la reunión.
- Si falla la conexión en vivo, la captura local continúa. Si falla la generación del acta, ábrela en el historial y pulsa **Generar acta**.
- Puedes borrar el audio y el acta desde el historial. La captura local admite reuniones de hasta tres horas. Las voces superpuestas y el eco pueden afectar la transcripción y la atribución.

## Integraciones

- [Core Audio](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps) para el sonido del Mac. AVFoundation para el micrófono.
- [OpenAI Realtime Translation](https://developers.openai.com/api/docs/guides/realtime-translation) para subtítulos en vivo, [GPT-Transcribe](https://developers.openai.com/api/docs/guides/speech-to-text) para la transcripción final por canal y [GPT-6 Luna](https://developers.openai.com/api/docs/models/gpt-6-luna) con respuestas estructuradas para traducción y resumen.
- [whisper.cpp](https://github.com/ggml-org/whisper.cpp) y su [modelo multilingüe base cuantizado](https://huggingface.co/ggerganov/whisper.cpp/blob/main/ggml-base-q5_1.bin) para transcripción local durante y después de la reunión.
- [DeepSeek Chat Completions](https://api-docs.deepseek.com/api/create-chat-completion/) y [Claude Messages](https://platform.claude.com/docs/en/api/messages/create) para traducción y resumen.

## Pruebas locales

```sh
swift test
```

Las pruebas usan audio sintético y respuestas de API simuladas. Cubren la mezcla de las dos fuentes, la recuperación del WAV, la exportación bilingüe, los cortes de audio en vivo, la detección de segmentos sin traducir y el enrutamiento de solicitudes a los proveedores de texto.
