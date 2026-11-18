# Spec: el «!» de permiso se va cuando el pedido se resuelve solo

Estado: **aprobado** (18/11/2026). Pasos 1 y 2 hechos; el 3 sale con la 0.1.3.

## 1. Problema

El 18/11/2026 a las 11:11, en la sesión «PAGINAS NUEVAS» (proyecto ecommerce), Claude pidió permiso para un `rm`. Su control de seguridad no deja aprobar ese comando solo, ni siquiera con «bypass permissions». Nadie respondió, y a los 2 minutos Claude lo rechazó solo y siguió trabajando.

Hive se quedó con el «!» naranja («Necesita permiso») en tres lugares: la pestaña, el proyecto y el ícono. Ahí no había nada que hacer: Claude trabajaba.

## 2. Causa

- **Por qué Hive ignora las otras herramientas.** Mientras el diálogo de permiso está abierto, otras herramientas de Claude pueden arrancar o terminar en paralelo. Eso no responde el pedido, así que Hive las ignora a propósito.
- **Cuándo se va hoy el «!».** Se va cuando pasa alguna de estas cosas:
  - corre la herramienta que pidió el permiso;
  - apretás Enter o Esc en la terminal;
  - termina el turno.
- **Por qué queda trabado.** Un pedido que se resuelve solo no cumple ninguna de esas condiciones: la herramienta no corre, vos no tocaste nada y el turno sigue. Se resuelve solo cuando el pedido se vence o lo rechaza un control automático. Entonces el «!» queda hasta que Claude termina, y eso puede tardar una hora.

## 3. Arreglo

Claude Code (desde 2.1.323, la más vieja instalada acá) tiene el aviso `PostToolBatch`. Llega una vez que se resolvieron todas las herramientas de una tanda, aprobadas, rechazadas o vencidas, y antes de que Claude siga.

1. Hive se suscribe a `PostToolBatch`, igual que a los otros avisos de herramientas.
2. Si la sesión dice «Necesita permiso» por un pedido de esa tanda, pasa a «Trabajando». Ese pedido ya no puede estar esperándote.
3. Cada agente se resuelve con su propia tanda:
   - el pedido de un subagente se resuelve solo con la tanda de ese subagente (el aviso trae su `agent_id`);
   - la tanda del agente principal no toca el pedido de un subagente, y al revés.
4. Si el pedido te había marcado la sesión como «sin ver», esa marca también se va, junto con el punto del proyecto, el número del Dock y el aviso del sistema. Lo único que había para ver era el pedido. Si ya tenía algo sin ver de antes, como una respuesta, la marca queda.
5. Lo de hoy sigue igual:
   - las herramientas en paralelo no sacan el «!» mientras el diálogo está abierto;
   - Enter, Esc y el fin del turno lo siguen sacando.

**Fuera de alcance:** avisarte qué quiso hacer Claude. Ya te lo cuenta en la terminal.

## 4. Compatibilidad

Alguien con una versión de Claude Code que no conoce `PostToolBatch` no puede perder los demás avisos. Antes de escribir código, se verifica con una corrida real:

- **Qué trae el aviso.** Que llegue después de un rechazo, que incluya la herramienta rechazada y que traiga `agent_id` en un subagente.
- **Qué pasa con un nombre de aviso desconocido.** Que no rompa los demás hooks.
  - Si los rompe, Hive se suscribe a `PostToolBatch` solo cuando la versión instalada lo conoce.

La corrida usa tu cuenta de Claude, con dos o tres pedidos mínimos.

## 5. Plan

| Paso | Qué | Criterio de aceptación |
|---|---|---|
| 1. Verificar | Corrida real con Claude Code: el rechazo y la tanda, un subagente, un aviso desconocido | El aviso trae lo que asume este spec. Si no, vuelvo con otra propuesta antes de programar |
| 2. Código | Suscripción a `PostToolBatch`, y que el permiso recuerde de qué agente es | Tests: el pedido vencido pasa a «Trabajando»; las herramientas en paralelo siguen sin sacarlo; las tandas de subagente y principal no se pisan. Pasan todos los tests de Hive |
| 3. Publicar | Sale en la 0.1.3, junto con «Seguir en otro dispositivo» | Con tu aprobación, como siempre |
