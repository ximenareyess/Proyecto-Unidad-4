
INCLUDE Irvine32.inc

; ---- API de Windows que Irvine32.inc podria no declarar ----
; (si el ensamblador marca "prototipo duplicado", borra la linea)
GetLogicalDrives PROTO
GetDriveTypeA    PROTO, lpRoot:PTR BYTE

; ---- Constantes ----
FILA_ESTADO      EQU 6
ANCHO_CAMPO      EQU 60
MAX_LECT         EQU 256
LONG_TEMP        EQU 16
LONG_SITIO       EQU 64
DRIVE_REMOVABLE  EQU 2

ACCESO_LECTURA   EQU 80000000h
ACCESO_ESCRITURA EQU 40000000h
COMPARTIR_LEER   EQU 1
ABRIR_EXISTENTE  EQU 3
CREAR_SIEMPRE    EQU 2
ATRIB_NORMAL     EQU 80h

.data
titulo       BYTE "ESTACION DE MONITOREO (USB)",0
msgEspera    BYTE "Esperando memoria USB...",0
msgDetectada BYTE "USB detectada: ",0
msgLeyendo   BYTE "Leyendo archivo...",0
msgLectura   BYTE "Lectura ",0
msgDosP      BYTE ": ",0
msgC         BYTE " C",0
msgFin       BYTE "Proceso terminado. Puede retirar la USB.",0
msgErrLec    BYTE "Error al abrir lecturas.csv",0
msgErrEsc    BYTE "Error al escribir resultados.csv",0

txtSitio     BYTE "SITIO=",0
txtInt       BYTE "INTERVALO_MS=",0
txtEnc       BYTE "sitio,numero,temperatura_c",0Dh,0Ah,0

; La primera letra se reemplaza con la unidad detectada
rutaRaiz     BYTE "A:\",0
rutaIni      BYTE "A:\sensor.ini",0
rutaCsv      BYTE "A:\lecturas.csv",0
rutaRes      BYTE "A:\resultados.csv",0

previo       DWORD 0          ; mascara de unidades de la vuelta anterior
estado       DWORD 0          ; 0 = esperando, 1 = sesion atendida
unidadActiva DWORD 0          ; indice de bit (0=A, 1=B, ...)
intervalo    DWORD 0
leidos       DWORD ?
escritos     DWORD ?
sitio        BYTE 64 DUP(0)
bufIni       BYTE 2048 DUP(0)
bufCsv       BYTE 16384 DUP(0)
tabla        BYTE MAX_LECT*LONG_TEMP DUP(0)
bufRes       BYTE 32768 DUP(0)

.code
;=============================================================
;                 PROCESAMIENTO DE TEXTO
;=============================================================

;-------------------------------------------------------------
; Extrae la siguiente linea de un buffer (sin CR/LF, sin espacios
; en los extremos). Salta el BOM UTF-8.
; EAX = 1 si obtuvo linea, 0 si ya no hay datos.
;-------------------------------------------------------------
SiguienteLinea PROC USES ebx esi edi, bufP:PTR BYTE, longBuf:DWORD, pPos:PTR DWORD, linea:PTR BYTE, capLinea:DWORD
    mov ebx, pPos
    mov esi, [ebx]                 ; esi = posicion actual
    cmp esi, longBuf
    jae sinDatos

    ; --- BOM UTF-8 (EF BB BF) solo al inicio ---
    test esi, esi
    jnz sinBom
    cmp longBuf, 3
    jb sinBom
    mov edx, bufP
    cmp BYTE PTR [edx], 0EFh
    jne sinBom
    cmp BYTE PTR [edx+1], 0BBh
    jne sinBom
    cmp BYTE PTR [edx+2], 0BFh
    jne sinBom
    mov esi, 3
sinBom:
    mov edi, linea
    mov edx, bufP
    xor ecx, ecx                   ; ecx = caracteres copiados
    mov ebx, capLinea
    dec ebx                        ; maximo a copiar
copia:
    cmp esi, longBuf
    jae finLinea
    mov al, [edx+esi]
    inc esi
    cmp al, 0Ah                    ; LF: fin de linea
    je finLinea
    cmp al, 0Dh                    ; CR: se ignora
    je copia
    cmp ecx, ebx
    jae copia                      ; linea demasiado larga: se descarta el resto
    mov [edi+ecx], al
    inc ecx
    jmp copia

finLinea:
    mov BYTE PTR [edi+ecx], 0
    mov ebx, pPos
    mov [ebx], esi                 ; guardar nueva posicion

    ; --- quitar espacios/tab finales ---
recorta:
    test ecx, ecx
    jz iniEsp
    mov al, BYTE PTR [edi+ecx-1]
    cmp al, ' '
    je quitaFin
    cmp al, 9
    jne iniEsp
quitaFin:
    dec ecx
    mov BYTE PTR [edi+ecx], 0
    jmp recorta

    ; --- quitar espacios/tab iniciales ---
iniEsp:
    xor edx, edx
buscaIni:
    mov al, [edi+edx]
    cmp al, ' '
    je incIni
    cmp al, 9
    jne desplaza
incIni:
    inc edx
    jmp buscaIni
desplaza:
    test edx, edx
    jz listo
    xor ecx, ecx
mueve:
    mov al, [edi+edx]
    mov [edi+ecx], al
    inc edx
    inc ecx
    test al, al
    jnz mueve
listo:
    mov eax, 1
    ret
sinDatos:
    xor eax, eax
    ret
SiguienteLinea ENDP

;-------------------------------------------------------------
; EAX = 1 si 'cad' empieza con 'pat' (sin distinguir mayusculas)
;-------------------------------------------------------------
Prefijo PROC USES ebx esi edi, cad:PTR BYTE, pat:PTR BYTE
    mov esi, cad
    mov edi, pat
sigCar:
    mov al, [edi]
    test al, al
    jz esPrefijo
    mov bl, [esi]
    cmp al, 'A'
    jb m1
    cmp al, 'Z'
    ja m1
    add al, 32
m1:
    cmp bl, 'A'
    jb m2
    cmp bl, 'Z'
    ja m2
    add bl, 32
m2:
    cmp al, bl
    jne noPrefijo
    inc esi
    inc edi
    jmp sigCar
esPrefijo:
    mov eax, 1
    ret
noPrefijo:
    xor eax, eax
    ret
Prefijo ENDP

;-------------------------------------------------------------
; EAX = 1 si la cadena es un numero tipo 24.6, -3, +5.25
;-------------------------------------------------------------
EsNumero PROC USES ebx esi, cad:PTR BYTE
    mov esi, cad
    xor ebx, ebx                   ; contador de digitos
    mov al, [esi]
    cmp al, '-'
    je signo
    cmp al, '+'
    jne parteEntera
signo:
    inc esi
parteEntera:
    movzx eax, BYTE PTR [esi]
    sub eax, '0'
    cmp eax, 9
    ja puntoDec
    inc esi
    inc ebx
    jmp parteEntera
puntoDec:
    cmp BYTE PTR [esi], '.'
    jne verifica
    inc esi
parteDec:
    movzx eax, BYTE PTR [esi]
    sub eax, '0'
    cmp eax, 9
    ja verifica
    inc esi
    inc ebx
    jmp parteDec
verifica:
    test ebx, ebx
    jz noNum
    cmp BYTE PTR [esi], 0
    jne noNum
    mov eax, 1
    ret
noNum:
    xor eax, eax
    ret
EsNumero ENDP

;-------------------------------------------------------------
; Lee SITIO= e INTERVALO_MS= del buffer del .ini.
; EAX = 1 si ambos son validos.
;-------------------------------------------------------------
ParseIni PROC USES ebx esi edi, bufP:PTR BYTE, longBuf:DWORD, pSitio:PTR BYTE, pInterv:PTR DWORD
    LOCAL linea[128]:BYTE
    LOCAL posAct:DWORD, haySitio:DWORD, hayInt:DWORD
    mov posAct, 0
    mov haySitio, 0
    mov hayInt, 0
leer:
    INVOKE SiguienteLinea, bufP, longBuf, ADDR posAct, ADDR linea, 128
    test eax, eax
    jz terminar

    INVOKE Prefijo, ADDR linea, ADDR txtSitio
    test eax, eax
    jz probarInt
    ; --- copiar el nombre del sitio ---
    lea esi, linea
    add esi, 6
    mov edi, pSitio
    xor ecx, ecx
cpSitio:
    cmp ecx, LONG_SITIO-1
    jae finSitio
    mov al, [esi+ecx]
    test al, al
    jz finSitio
    mov [edi+ecx], al
    inc ecx
    jmp cpSitio
finSitio:
    mov BYTE PTR [edi+ecx], 0
    mov haySitio, 0
    test ecx, ecx
    jz leer
    mov haySitio, 1
    jmp leer

probarInt:
    INVOKE Prefijo, ADDR linea, ADDR txtInt
    test eax, eax
    jz leer
    lea esi, linea
    add esi, 13
    xor ebx, ebx                   ; valor
    xor ecx, ecx                   ; digitos
digito:
    movzx eax, BYTE PTR [esi]
    sub eax, '0'
    cmp eax, 9
    ja finDigitos
    imul ebx, ebx, 10
    add ebx, eax
    cmp ebx, 3600000
    ja leer                        ; demasiado grande: se ignora
    inc esi
    inc ecx
    jmp digito
finDigitos:
    cmp BYTE PTR [esi], 0
    jne leer
    test ecx, ecx
    jz leer
    test ebx, ebx
    jz leer
    mov eax, pInterv
    mov [eax], ebx
    mov hayInt, 1
    jmp leer

terminar:
    xor eax, eax
    cmp haySitio, 0
    je salir0
    cmp hayInt, 0
    je salir0
    mov eax, 1
salir0:
    ret
ParseIni ENDP

;-------------------------------------------------------------
; Salta el encabezado y copia cada temperatura (como TEXTO) a
; tabla[i*LONG_TEMP]. EAX = cuantas copio.
;-------------------------------------------------------------
ExtraerLecturas PROC USES ebx esi edi, bufP:PTR BYTE, longBuf:DWORD, pTabla:PTR BYTE, maxLect:DWORD
    LOCAL linea[128]:BYTE
    LOCAL posAct:DWORD, cab:DWORD, cuenta:DWORD
    mov posAct, 0
    mov cab, 1
    mov cuenta, 0
sigLinea:
    mov eax, cuenta
    cmp eax, maxLect
    jae finExt
    INVOKE SiguienteLinea, bufP, longBuf, ADDR posAct, ADDR linea, 128
    test eax, eax
    jz finExt
    cmp cab, 0
    je dato
    mov cab, 0                     ; la primera linea es el encabezado
    jmp sigLinea
dato:
    lea esi, linea
    cmp BYTE PTR [esi], 0
    je sigLinea                    ; linea vacia
    INVOKE EsNumero, ADDR linea
    test eax, eax
    jz sigLinea                    ; no numerica
    lea esi, linea
    xor ecx, ecx
medir:
    cmp BYTE PTR [esi+ecx], 0
    je medido
    inc ecx
    jmp medir
medido:
    cmp ecx, LONG_TEMP
    jae sigLinea                   ; demasiado larga
    mov eax, cuenta
    imul eax, LONG_TEMP
    mov edi, pTabla
    add edi, eax
    xor edx, edx
copiaT:
    mov al, [esi+edx]
    mov [edi+edx], al
    inc edx
    test al, al
    jnz copiaT
    inc cuenta
    jmp sigLinea
finExt:
    mov eax, cuenta
    ret
ExtraerLecturas ENDP

;-------------------------------------------------------------
; Anexar: copia la cadena en ESI al destino EDI (avanza EDI,
; no copia el 0 final). Convencion propia por registros.
;-------------------------------------------------------------
Anexar PROC
ap1:
    mov al, [esi]
    test al, al
    jz ap2
    mov [edi], al
    inc esi
    inc edi
    jmp ap1
ap2:
    ret
Anexar ENDP

;-------------------------------------------------------------
; AnexarNum: escribe EAX en decimal en EDI (avanza EDI).
;-------------------------------------------------------------
AnexarNum PROC
    push ebx
    push edx
    mov ebx, 10
    xor ecx, ecx
dv:
    xor edx, edx
    div ebx
    add dl, '0'
    push edx
    inc ecx
    test eax, eax
    jnz dv
sc:
    pop edx
    mov [edi], dl
    inc edi
    loop sc
    pop edx
    pop ebx
    ret
AnexarNum ENDP

;-------------------------------------------------------------
; Construye el texto de resultados.csv. EAX = longitud.
;-------------------------------------------------------------
ArmarResultados PROC USES ebx esi edi, pSitio:PTR BYTE, pTabla:PTR BYTE, cuenta:DWORD, pSalida:PTR BYTE
    mov edi, pSalida
    mov esi, OFFSET txtEnc
    call Anexar
    xor ebx, ebx                   ; i = 0
fila:
    cmp ebx, cuenta
    jae finArmar
    mov esi, pSitio
    call Anexar
    mov BYTE PTR [edi], ','
    inc edi
    lea eax, [ebx+1]               ; numero consecutivo
    call AnexarNum
    mov BYTE PTR [edi], ','
    inc edi
    mov eax, ebx
    imul eax, LONG_TEMP
    mov esi, pTabla
    add esi, eax
    call Anexar
    mov BYTE PTR [edi], 0Dh
    inc edi
    mov BYTE PTR [edi], 0Ah
    inc edi
    inc ebx
    jmp fila
finArmar:
    mov BYTE PTR [edi], 0
    mov eax, edi
    sub eax, pSalida
    ret
ArmarResultados ENDP

;=============================================================
;                    CONSOLA
;=============================================================
LimpiarCampo PROC USES eax ecx edx
    mov dh, FILA_ESTADO
    mov dl, 0
    call Gotoxy
    mov ecx, ANCHO_CAMPO
L1:
    mov al, ' '
    call WriteChar
    loop L1
    ret
LimpiarCampo ENDP

MostrarMsg PROC USES eax edx, pMsg:PTR BYTE, color:DWORD
    mov eax, color
    call SetTextColor
    call LimpiarCampo
    mov dh, FILA_ESTADO
    mov dl, 0
    call Gotoxy
    mov edx, pMsg
    call WriteString
    ret
MostrarMsg ENDP

MostrarEspera PROC
    INVOKE MostrarMsg, ADDR msgEspera, lightGray + black*16
    ret
MostrarEspera ENDP

MostrarLectura PROC USES eax edx, i:DWORD
    INVOKE MostrarMsg, ADDR msgLectura, lightGreen + black*16
    mov eax, i
    inc eax
    call WriteDec
    mov edx, OFFSET msgDosP
    call WriteString
    mov eax, i
    imul eax, LONG_TEMP
    lea edx, tabla[eax]
    call WriteString
    mov edx, OFFSET msgC
    call WriteString
    ret
MostrarLectura ENDP

;=============================================================
;                    ARCHIVOS
;=============================================================
; Devuelve EAX = bytes leidos o -1. Solo se usan los bytes que
; ReadFile indica en 'leidos'.
LeerArchivo PROC USES ebx, ruta:PTR BYTE, buf:PTR BYTE, capacidad:DWORD
    LOCAL ok:DWORD
    INVOKE CreateFileA, ruta, ACCESO_LECTURA, COMPARTIR_LEER, 0, \
           ABRIR_EXISTENTE, ATRIB_NORMAL, 0
    cmp eax, -1                    ; INVALID_HANDLE_VALUE
    je fallo
    mov ebx, eax
    mov leidos, 0
    mov ecx, capacidad
    dec ecx                        ; deja lugar para el 0 final
    INVOKE ReadFile, ebx, buf, ecx, ADDR leidos, 0
    mov ok, eax
    INVOKE CloseHandle, ebx
    cmp ok, 0
    je fallo
    mov ecx, leidos
    mov edx, buf
    mov BYTE PTR [edx+ecx], 0
    mov eax, leidos
    ret
fallo:
    mov eax, -1
    ret
LeerArchivo ENDP

; EAX = 1 si se guardaron exactamente los bytes previstos, 0 si error.
EscribirArchivo PROC USES ebx, ruta:PTR BYTE, buf:PTR BYTE, longitud:DWORD
    LOCAL ok:DWORD
    INVOKE CreateFileA, ruta, ACCESO_ESCRITURA, 0, 0, \
           CREAR_SIEMPRE, ATRIB_NORMAL, 0
    cmp eax, -1
    je fallo
    mov ebx, eax
    mov escritos, 0
    INVOKE WriteFile, ebx, buf, longitud, ADDR escritos, 0
    mov ok, eax
    INVOKE CloseHandle, ebx        ; siempre se cierra el archivo
    cmp ok, 0
    je fallo
    mov eax, escritos
    cmp eax, longitud
    jne fallo
    mov eax, 1
    ret
fallo:
    xor eax, eax
    ret
EscribirArchivo ENDP

;=============================================================
;                    SESION COMPLETA
;=============================================================
; Evalua una unidad nueva. Si tiene sensor.ini valido ejecuta
; TODA la sesion y devuelve EAX=1. Si no, EAX=0 (seguir esperando).
IntentarUnidad PROC USES ebx esi edi, indice:DWORD
    mov eax, indice
    add al, 'A'
    mov rutaRaiz, al
    mov rutaIni, al
    mov rutaCsv, al
    mov rutaRes, al

    INVOKE GetDriveTypeA, ADDR rutaRaiz
    cmp eax, DRIVE_REMOVABLE
    jne noUsb

    ; ---- Etapa 2: buscar perfil ----
    INVOKE LeerArchivo, ADDR rutaIni, ADDR bufIni, SIZEOF bufIni
    cmp eax, -1
    je noUsb
    INVOKE ParseIni, ADDR bufIni, eax, ADDR sitio, ADDR intervalo
    test eax, eax
    jz noUsb

    INVOKE MostrarMsg, ADDR msgDetectada, cyan + black*16
    mov edx, OFFSET sitio
    call WriteString
    mov eax, 1200
    call Delay

    ; ---- Etapa 3: abrir lecturas.csv ----
    INVOKE MostrarMsg, ADDR msgLeyendo, white + blue*16
    mov eax, 1200
    call Delay
    INVOKE LeerArchivo, ADDR rutaCsv, ADDR bufCsv, SIZEOF bufCsv
    cmp eax, -1
    je errLec
    INVOKE ExtraerLecturas, ADDR bufCsv, eax, ADDR tabla, MAX_LECT
    mov esi, eax                   ; esi = numero de lecturas

    ; ---- Etapa 4: mostrar una lectura por intervalo ----
    xor edi, edi
mostrar:
    cmp edi, esi
    jae guardar
    INVOKE MostrarLectura, edi
    mov eax, intervalo
    call Delay
    inc edi
    jmp mostrar

    ; ---- Etapa 5: guardar resultados.csv ----
guardar:
    INVOKE ArmarResultados, ADDR sitio, ADDR tabla, esi, ADDR bufRes
    mov ebx, eax                   ; longitud del texto generado
    INVOKE EscribirArchivo, ADDR rutaRes, ADDR bufRes, ebx
    test eax, eax
    jz errEsc
    INVOKE MostrarMsg, ADDR msgFin, lightGreen + black*16
    mov eax, 1
    ret

errLec:
    INVOKE MostrarMsg, ADDR msgErrLec, lightRed + black*16
    mov eax, 1
    ret
errEsc:
    INVOKE MostrarMsg, ADDR msgErrEsc, lightRed + black*16
    mov eax, 1
    ret
noUsb:
    xor eax, eax
    ret
IntentarUnidad ENDP

;=============================================================
main PROC
    call Clrscr
    mov eax, white + black*16
    call SetTextColor
    mov dh, 2
    mov dl, 0
    call Gotoxy
    mov edx, OFFSET titulo
    call WriteString
    call MostrarEspera

bucle:
    INVOKE GetLogicalDrives
    mov ebx, eax                   ; ebx = unidades actuales (1 bit por letra)
    cmp estado, 1
    je retenida

    ; ---- Estado ESPERA: buscar bits que aparecieron ----
    mov eax, previo
    not eax
    and eax, ebx                   ; nuevas = actual AND (NOT previo)
    mov previo, ebx
    test eax, eax
    jz dormir
    mov edi, eax
    xor esi, esi
buscaBit:
    bt edi, esi
    jnc sigBit
    INVOKE IntentarUnidad, esi
    test eax, eax
    jnz iniciada
sigBit:
    inc esi
    cmp esi, 26
    jb buscaBit
    jmp dormir
iniciada:
    mov estado, 1
    mov unidadActiva, esi
    jmp dormir

    ; ---- Estado RETENIDA: conservar mensaje final/error hasta retirar ----
retenida:
    mov previo, ebx
    mov ecx, unidadActiva
    bt ebx, ecx
    jc dormir                      ; sigue conectada
    mov estado, 0                  ; fue retirada
    call MostrarEspera

dormir:
    mov eax, 300
    call Delay
    jmp bucle

    exit
main ENDP
END main