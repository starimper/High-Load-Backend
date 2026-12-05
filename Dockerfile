FROM maven:3.9.9-eclipse-temurin-21 AS build
WORKDIR /build
COPY pom.xml .
COPY src ./src
RUN mvn -B -P!grpc-java -DskipTests package dependency:copy-dependencies -DincludeScope=runtime -DoutputDirectory=target/dependency

FROM eclipse-temurin:21-jre
WORKDIR /app
COPY --from=build /build/target/classes ./classes
COPY --from=build /build/target/dependency ./lib
RUN mkdir -p data/blobs && chown -R 10001:10001 /app
EXPOSE 8080
USER 10001:10001
ENTRYPOINT ["sh", "-c", "exec java -XX:MaxRAMPercentage=70 -Dpastebin.bind=${PASTE_BIND:-0.0.0.0} -cp 'classes:lib/*' kz.kbtu.pastebin.ServerMain --protocol rest --rest-port 8080 --postgres-url \"$DATABASE_URL\" --postgres-user \"$DATABASE_USER\" --postgres-password \"$DATABASE_PASSWORD\" --postgres-pool-size 2"]
